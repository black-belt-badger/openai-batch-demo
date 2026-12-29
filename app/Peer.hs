{-# LANGUAGE OverloadedStrings #-}
module Peer (Scenario(..), withPeer, fixture) where

import Data.Aeson (Value(String), decode, decodeStrict', encode, object, (.=))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as L
import qualified Data.Text.IO as T
import Data.IORef
import qualified Network.HTTP.Client as H
import Network.HTTP.Types
import qualified Network.Wai as W
import Network.Wai.Handler.Warp (testWithApplication)
import Network.Wai.Parse (FileInfo(..), lbsBackEnd, parseRequestBody)
import OpenAI.Batch.Client (Client, newClientWithManager)
import Paths_openai_batch_demo (getDataFileName)
import System.IO.Error (isDoesNotExistError, tryIOError)
import System.IO (hPutStrLn, stderr)

data Scenario = Completed | Expired | InvalidIds deriving Eq

fixture :: FilePath -> IO BS.ByteString
fixture name = getDataFileName ("fixtures/" ++ name ++ ".jsonl") >>= BS.readFile

-- The client keeps its usual URL builder. Its only possible network destination
-- here is the ephemeral IPv4 loopback listener, even if a proxy is configured.
withPeer :: Scenario -> (Client -> IO a) -> IO a
withPeer scenario action = do
  polls <- newIORef (0 :: Int)
  inputs <- fixture "inputs"
  let expected = parseRows inputs
      peer req respond = do
        hPutStrLn stderr ("trace " ++ B8.unpack (W.requestMethod req <> " " <> W.rawPathInfo req))
        let json = W.responseLBS status200 [(hContentType,"application/json")] . encode
            reject = respond (W.responseLBS status400 [] "unexpected fixture request")
            job state files = json (object $
              ["object" .= String "batch","id" .= String "batch-demo","endpoint" .= String "/v1/responses",
               "input_file_id" .= String "file-input","completion_window" .= String "24h",
               "created_at" .= (1 :: Int),"status" .= String state] ++ files)
            replyJob state files = do
              T.hPutStrLn stderr ("peer status " <> state)
              respond (job state files)
            content name = do
              result <- tryIOError (fixture name)
              case result of
                Right bytes -> respond (W.responseLBS status200 [(hContentType,"application/octet-stream")] (L.fromStrict bytes))
                Left err | isDoesNotExistError err -> respond (W.responseLBS status404 [("x-request-id","req-file")] "")
                         | otherwise -> ioError err
        case (W.requestMethod req, W.pathInfo req) of
          ("POST",["v1","files"]) -> do
            (params,files) <- parseRequestBody lbsBackEnd req
            case files of
              [("file",f)] | lookup "purpose" params == Just "batch", fileName f == "requests.jsonl",
                             Just rows <- parseRows (L.toStrict (fileContent f)), Just rows == expected ->
                respond (json (object ["object" .= String "file","id" .= String "file-input"]))
              _ -> reject
          ("POST",["v1","batches"]) -> do
            body <- W.strictRequestBody req
            if decode body == Just (object ["input_file_id" .= String "file-input",
                 "endpoint" .= String "/v1/responses","completion_window" .= String "24h"])
              then replyJob "validating" []
              else reject
          ("GET",["v1","batches","batch-demo"]) -> do
            first <- atomicModifyIORef' polls (\n -> (n+1,n==0))
            let files = ["output_file_id" .= String "file-output"]
            if first then replyJob "in_progress" []
              else if scenario == Completed then replyJob "completed" files
              else replyJob "expired" (("error_file_id" .= String "file-errors"):files)
          ("GET",["v1","files","file-output","content"]) ->
            content (if scenario == Completed then "completed" else "green")
          ("GET",["v1","files","file-errors","content"]) | scenario /= Completed ->
            content (if scenario == Expired then "expired" else "invalid-ids")
          _ -> reject
  testWithApplication (pure peer) $ \port -> do
    let route req
          | H.host req == "api.openai.com" && H.secure req =
              pure req {H.host = "127.0.0.1", H.secure = False, H.port = port}
          | H.host req == "127.0.0.1" && H.port req == port && not (H.secure req) = pure req
          | otherwise = fail "unexpected origin"
    manager <- H.newManager (H.managerSetProxy H.noProxy H.defaultManagerSettings)
      { H.managerModifyRequest = route, H.managerResponseTimeout = H.responseTimeoutMicro 2000000 }
    action (newClientWithManager manager "loopback-fixture")

parseRows :: BS.ByteString -> Maybe [Value]
parseRows = traverse decodeStrict' . B8.lines

{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Monad (forM, forM_, unless)
import qualified Data.Map.Strict as Map
import Data.Maybe (catMaybes)
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.IO as T
import qualified OpenAI.Batch as B
import OpenAI.Batch.Client
import qualified OpenAI.Batch.JSONL as J
import qualified OpenAI.Responses as R
import Peer
import System.Environment (getArgs)
import System.Exit (die, exitFailure)
import System.IO (stderr)

main :: IO ()
main = do
  args <- getArgs
  scenario <- case args of
    ["completed"] -> pure Completed
    ["expired"] -> pure Expired
    ["invalid-ids"] -> pure InvalidIds
    _ -> die "usage: batch-demo completed|expired|invalid-ids"
  ok <- withPeer scenario run
  unless ok exitFailure

checked :: Show e => String -> Either e a -> IO a
checked stage = either (die . ((stage ++ ": ") ++) . show) pure

run :: Client -> IO Bool
run client = do
  inputs <- fixture "inputs" >>= checked "input" . J.decodeInputs
  bytes <- checked "encode" (J.encodeInputs inputs)
  fid <- uploadBatchInput client "requests.jsonl" bytes >>= checked "upload"
  submitted <- createBatch client (B.CreateBatch fid Nothing Nothing) >>= checked "submit"
  job <- pollBatch client (B.batchId submitted) (PollOptions 3000000 10000) >>= checked "poll"
  T.hPutStrLn stderr ("job " <> T.pack (show (B.status job)))
  files <- forM (catMaybes [B.outputFileId job,B.errorFileId job]) $ \file@(B.FileId name) -> do
    content <- getFileContent client file >>= checked ("fetch " ++ T.unpack name)
    checked (T.unpack name) (J.decodeResults content)
  let ids = [key | J.InputRow key _ <- inputs]
      report = J.reconcile (Set.fromList ids) (concat files)
      problems = [("missing",J.missing report),("duplicate",J.duplicates report),("unexpected",J.unexpected report)]
  outcomes <- forM ids $ \key -> case Map.lookup key (J.matched report) of
    Nothing -> pure False
    Just row -> printRow key (J.result row)
  forM_ problems $ \(label,keys) -> forM_ (Set.toAscList keys) $ \(J.CustomId key) ->
    T.hPutStrLn stderr (label <> " " <> key)
  pure (B.status job == B.Completed && and outcomes && all (Set.null . snd) problems)

printRow :: J.CustomId -> J.Result -> IO Bool
printRow (J.CustomId key) outcome = case outcome of
  J.Success _ _ response -> T.putStrLn (key <> " ok " <> R.responseId response) >> pure True
  J.RequestFailure code message -> failure (code <> " " <> message)
  J.HttpFailure status rid body -> failure (T.pack (show status) <> " " <> rid <> " " <> T.pack (show body))
  where
    failure detail = T.hPutStrLn stderr (key <> " error " <> detail) >> pure False

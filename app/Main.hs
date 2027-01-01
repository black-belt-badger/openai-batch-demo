{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Monad (forM, forM_, unless)
import Data.Bifunctor (first)
import Data.Either (partitionEithers)
import Data.List (nub)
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
  files <- mapM (readResultFile client) (nub (catMaybes [B.outputFileId job, B.errorFileId job]))
  let (fileErrors, decoded) = partitionEithers files
      complete = null fileErrors
      ids = [key | J.InputRow key _ <- inputs]
      report = J.reconcile (Set.fromList ids) (concat decoded)
      problems = [("missing", J.missing report) | complete]
              ++ [("duplicate", J.duplicates report), ("unexpected", J.unexpected report)]
  forM_ fileErrors (T.hPutStrLn stderr)
  outcomes <- forM ids $ \key -> case Map.lookup key (J.matched report) of
    Nothing -> pure False
    Just row -> printRow complete key (J.result row)
  forM_ problems $ \(label,keys) -> forM_ (Set.toAscList keys) $ \(J.CustomId key) ->
    T.hPutStrLn stderr (label <> " " <> key)
  pure (complete && B.status job == B.Completed && and outcomes && all (Set.null . snd) problems)

readResultFile :: Client -> B.FileId -> IO (Either T.Text [J.ResultRow])
readResultFile client file@(B.FileId name) = do
  reply <- getFileContent client file
  pure $ case reply of
    Left err -> Left ("fetch " <> name <> ": " <> T.pack (show err))
    Right bytes -> first (\err -> name <> ": " <> T.pack (show err)) (J.decodeResults bytes)

printRow :: Bool -> J.CustomId -> J.Result -> IO Bool
printRow complete (J.CustomId key) outcome = case outcome of
  J.Success _ _ response -> case R.responseStatus response of
    R.Present R.ResponseStatusCompleted -> emit True ("ok " <> R.responseId response)
    R.Present R.ResponseStatusIncomplete -> responseError "incomplete"
    R.Present R.ResponseStatusFailed -> responseError "failed"
    R.Present R.ResponseStatusCancelled -> responseError "cancelled"
    R.Present R.ResponseStatusQueued -> responseError "queued"
    R.Present R.ResponseStatusInProgress -> responseError "in_progress"
    R.Present (R.ResponseStatusUnknown _) -> responseError "unknown"
    R.Omitted -> responseError "missing"
  J.RequestFailure code message -> emit False ("error " <> code <> " " <> message)
  J.HttpFailure status rid body -> emit False
    ("error " <> T.pack (show status) <> " " <> rid <> " " <> T.pack (show body))
  where
    responseError status = emit False ("error response status " <> status)
    emit success detail = do
      let line = key <> " " <> detail
      if not complete then T.hPutStrLn stderr ("provisional " <> line)
        else if success then T.putStrLn line else T.hPutStrLn stderr line
      pure success

module Main where

import System.Exit (ExitCode(..))
import System.Process (readProcessWithExitCode)
import System.Timeout (timeout)
import Test.Hspec

main :: IO ()
main = hspec $ describe "offline batch-demo CLI" $ do
  let pollTrace = ["trace POST /v1/files","trace POST /v1/batches","peer status validating",
                   "trace GET /v1/batches/batch-demo","peer status in_progress","trace GET /v1/batches/batch-demo"]
      output = "trace GET /v1/files/file-output/content"
      errors = "trace GET /v1/files/file-errors/content"
      partialTrace = pollTrace ++ ["peer status expired","job Expired",output,errors]
      check mode code stdoutLines stderrLines =
        timeout 8000000 (readProcessWithExitCode "batch-demo" [mode] "")
          `shouldReturn` Just (code,unlines stdoutLines,unlines stderrLines)
  it "restores input order and response identity from a reversed completed file" $
    check "completed" ExitSuccess ["blue ok resp-blue","green ok resp-green"]
      (pollTrace ++ ["peer status completed","job Completed",output])
  it "keeps the successful response and reports the expired row from a separate file" $
    check "expired" (ExitFailure 1) ["green ok resp-green"]
      (partialTrace ++ ["blue error batch_expired window expired"])
  it "withholds ambiguous successes and diagnoses missing, duplicate and unexpected IDs" $
    check "invalid-ids" (ExitFailure 1) []
      (partialTrace ++ ["missing blue","duplicate green","unexpected orange"])

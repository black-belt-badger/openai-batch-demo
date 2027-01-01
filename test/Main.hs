module Main where

import Control.Monad (forM_)
import Data.List (findIndex, isPrefixOf, tails)
import Paths_openai_batch_demo (getDataFileName)
import System.Directory (copyFile, createDirectory, removeFile)
import System.Environment (getEnvironment)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Exit (ExitCode(..))
import System.Process (CreateProcess(env), proc, readCreateProcessWithExitCode, readProcessWithExitCode)
import System.Timeout (timeout)
import Test.Hspec

main :: IO ()
main = hspec $ describe "offline batch-demo CLI" $ do
  let pollTrace = ["trace POST /v1/files","trace POST /v1/batches","peer status validating",
                   "trace GET /v1/batches/batch-demo","peer status in_progress","trace GET /v1/batches/batch-demo"]
      output = "trace GET /v1/files/file-output/content"
      errors = "trace GET /v1/files/file-errors/content"
      completedTrace = pollTrace ++ ["peer status completed","job Completed",output]
      partialTrace = pollTrace ++ ["peer status expired","job Expired",output,errors]
      check mode code stdoutLines stderrLines =
        timeout 8000000 (readProcessWithExitCode "batch-demo" [mode] "")
          `shouldReturn` Just (code,unlines stdoutLines,unlines stderrLines)
  it "restores input order and response identity from a reversed completed file" $
    check "completed" ExitSuccess ["blue ok resp-blue","green ok resp-green"]
      completedTrace
  it "keeps the successful response and reports the expired row from a separate file" $
    check "expired" (ExitFailure 1) ["green ok resp-green"]
      (partialTrace ++ ["blue error batch_expired window expired"])
  it "withholds ambiguous successes and diagnoses missing, duplicate and unexpected IDs" $
    check "invalid-ids" (ExitFailure 1) []
      (partialTrace ++ ["missing blue","duplicate green","unexpected orange"])
  let withFixtures mode names prepare = withSystemTempDirectory "batch-result-files" $ \root -> do
        let fixtures = root </> "fixtures"
        createDirectory fixtures
        forM_ ("inputs" : names) $ \name -> do
          let filename = name ++ ".jsonl"
          source <- getDataFileName ("fixtures" </> filename)
          copyFile source (fixtures </> filename)
        _ <- prepare (\name -> fixtures </> (name ++ ".jsonl"))
        inherited <- getEnvironment
        let key = "openai_batch_demo_datadir"
            cmd = (proc "batch-demo" [mode])
              { env = Just ((key,root) : filter ((/= key) . fst) inherited) }
        timeout 8000000 (readCreateProcessWithExitCode cmd "")
      checkCompleted prepare diagnostic =
        withFixtures "completed" ["mixed"] prepare `shouldReturn`
          Just (ExitFailure 1,"green ok resp-green\n",unlines (completedTrace ++ [diagnostic]))
      incompleteField = "\"status\":\"incomplete\","
  it "reports an incomplete HTTP 200 row while keeping the completed sibling" $
    checkCompleted (\path -> copyFile (path "mixed") (path "completed"))
      "blue error response status incomplete"
  forM_ [(Just "failed","failed"), (Just "cancelled","cancelled"),
         (Just "queued","queued"), (Just "in_progress","in_progress"),
         (Nothing,"missing"), (Just "future_status","unknown")] $ \(status,label) ->
    it ("withholds success for response status " ++ label) $
      checkCompleted (\path -> do
        original <- readFile (path "mixed")
        case findIndex (isPrefixOf incompleteField) (tails original) of
          Nothing -> fail "mixed fixture is missing the incomplete status field"
          Just offset -> do
            let field = maybe "" (\value -> "\"status\":" ++ show value ++ ",") status
            writeFile (path "completed")
              (take offset original ++ field ++ drop (offset + length incompleteField) original))
        ("blue error response status " ++ label)
  let damagedCase edits diagnostics =
        withFixtures "expired" ["green","expired"]
          (\path -> forM_ edits $ \(name,edit) -> edit (path name))
          `shouldReturn` Just (ExitFailure 1,"",unlines (partialTrace ++ diagnostics))
      damage path = appendFile path "{\"id\":\n"
      bad name = name ++ ": RowError {errorLine = 2, problem = \"Unexpected end-of-input, expecting JSON value\"}"
  it "reads the error file after malformed output and reports the observed expiry as provisional" $
    damagedCase [("green",damage)] [bad "file-output","provisional blue error batch_expired window expired"]
  it "reports the observed success as provisional when the error file is malformed" $
    damagedCase [("expired",damage)] [bad "file-errors","provisional green ok resp-green"]
  it "identifies both malformed files without asserting missing IDs" $
    damagedCase [("green",damage),("expired",damage)] [bad "file-output",bad "file-errors"]
  it "keeps the HTTP status, request ID and file ID while fetching the surviving sibling" $
    damagedCase [("green",removeFile)] ["fetch file-output: HttpError 404 (Just \"req-file\") Nothing",
      "provisional blue error batch_expired window expired"]

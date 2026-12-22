{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.InvocationSpec
Description : A second registry binary reads its command line through Singular's invocation reader

A second binary (here a program called @other@) hands the shared reader its own program declaration, its own valued flags and switches and its own
retired environment variables. Its refusals are Singular's, in Singular's order, with its own name where a text names the program: a line is read over the
flags the binary accepts, then the settings the environment and the file give are added, then the tracing values are judged, then a retired environment
variable is refused by name, then the binary's own command reading decides. The order is the one Singular's own binary has, and every compound case
here is compared with Singular's own 'parseInvocationFrom' run on the same line with its own names, so that the second binary cannot drift from it.
-}
module Singular.CLI.InvocationSpec (spec) where

import Control.Monad (forM_, void)
import Data.Either (isRight)
import Data.List (isInfixOf)
import Data.Version (makeVersion)
import Singular.CLI.Command
    ( CLIError (..)
    , InvocationBinary (..)
    , loadInvocationSourcesFor
    , parseInvocationFrom
    , readInvocationFrom
    )
import Singular.CLI.FlagGroup
    ( commonFlagGroup
    , commonSwitches
    , traceFlags
    )
import Singular.CLI.Options
    ( Accepted (..)
    , Leaf (..)
    , Node (..)
    , Program (..)
    , Raw (..)
    , Shape (..)
    , readLine
    , standing
    , valued
    )
import Singular.CLI.Sources (Sources (..), noSources)
import Singular.CLI.Trace (TraceRequest (..))
import Test.Hspec

-- | A program that is not Singular: one command, one standing setting the environment and the file may give, and one flag only it owns.
other :: Program
other =
    Program
        { programName = "other"
        , programSummary = "A second registry binary."
        , programVersion = makeVersion [0]
        , programNodes =
            [ Runs
                Leaf
                    { leafName = "run"
                    , leafSummary = "Run"
                    , leafDescription = []
                    , leafShape =
                        Each
                            [ Needs (standing (valued "--koios-url" "URL" "The provider"))
                            , Takes (valued "--own" "VALUE" "Only this binary reads it")
                            ]
                    , leafWord = Nothing
                    , leafEnvironment = []
                    , leafExamples = []
                    , leafNotes = []
                    }
            ]
        , programFooter = []
        }

binary :: InvocationBinary
binary =
    InvocationBinary
        { binaryProgram = other
        , binaryValued = commonFlagGroup <> ["--own", "--config"] <> traceFlags
        , binarySwitches = commonSwitches
        , binaryRetiredEnvironment = ["OTHER_NODE_SOCKET"]
        }

-- | The binary reads a line to its raw flags, and asks for help when it says so.
read'
    :: [(String, String)] -> [String] -> Either CLIError (Raw, TraceRequest)
read' environment =
    readInvocationFrom
        binary
        Right
        (\(Raw _ flags) -> any ((== "--help") . fst) flags)
        (noSources environment)

readWith :: Sources -> [String] -> Either CLIError (Raw, TraceRequest)
readWith =
    readInvocationFrom
        binary
        Right
        (\(Raw _ flags) -> any ((== "--help") . fst) flags)

-- | What Singular's own binary says to the same compound input (its names for the program and the retired variable).
singularSays :: [(String, String)] -> [String] -> Either CLIError ()
singularSays environment args = void (parseInvocationFrom (noSources environment) args)

spec :: Spec
spec = describe
    "a second registry binary reads its line through the shared invocation reader"
    $ do
        it "shows no part of a provider address it read a line into" $ do
            let address = "http://user:secret@host/api?t=token"
                reading accepted = show . readLine accepted
                shown =
                    [ reading
                        (Accepted ["--koios-url"] [] [])
                        [address, "--koios-url", address]
                    , reading (Accepted [] [] []) ["--user:secret@host?t=token"]
                    ]
            unwords shown `shouldSatisfy` ("http://host/api" `isInfixOf`)
            forM_ ["user", "secret", "token"] $ \part ->
                unwords shown `shouldSatisfy` (not . (part `isInfixOf`))
        describe "its own flags" $ do
            it
                "reads a line over the common group and its own flag: every flag with its value, in the order the reader declares them (the common group, then its own flag), whatever order the line gives"
                $ do
                    let declared = Right [("--koios-url", Just "u"), ("--own", Just "x")]
                    fmap
                        (rawFlags . fst)
                        (read' [] ["run", "--own", "x", "--koios-url", "u"])
                        `shouldBe` declared
                    fmap
                        (rawFlags . fst)
                        (read' [] ["run", "--koios-url", "u", "--own", "x"])
                        `shouldBe` declared
            it "refuses a flag it does not read, naming itself" $
                fmap fst (read' [] ["run", "--bogus", "x"])
                    `shouldBe` Left (BadValue "--bogus" "is not a flag other reads")
        describe
            "its retired settings, and the order of refusals (the order of Singular's own binary)"
            $ do
                let retired = [("OTHER_NODE_SOCKET", "obsolete.socket")]
                    line = ["run", "--koios-url", "u"]
                it "a retired variable alone is refused by name as a removed setting" $
                    fmap fst (read' retired line)
                        `shouldBe` Left (RemovedSetting "OTHER_NODE_SOCKET")
                it "an unknown flag alone is refused as unknown" $
                    fmap fst (read' [] (line <> ["--unknown-flag"]))
                        `shouldBe` Left (BadValue "--unknown-flag" "is not a flag other reads")
                it "an invalid tracing value alone is refused" $
                    fmap fst (read' [] (line <> ["--trace=bogus"]))
                        `shouldBe` Left (BadValue "--trace" "is off, what or how")
                it
                    "an unknown flag and an invalid tracing value: the unknown flag first, in both token orders"
                    $ do
                        fmap fst (read' [] (line <> ["--unknown-flag", "--trace=bogus"]))
                            `shouldBe` Left (BadValue "--unknown-flag" "is not a flag other reads")
                        fmap fst (read' [] (line <> ["--trace=bogus", "--unknown-flag"]))
                            `shouldBe` Left (BadValue "--unknown-flag" "is not a flag other reads")
                it
                    "a retired variable and an invalid tracing value: the tracing value first"
                    $ fmap fst (read' retired (line <> ["--trace=bogus"]))
                        `shouldBe` Left (BadValue "--trace" "is off, what or how")
                it "a retired variable and an unknown flag: the unknown flag first" $
                    fmap fst (read' retired (line <> ["--unknown-flag"]))
                        `shouldBe` Left (BadValue "--unknown-flag" "is not a flag other reads")
                it "all three: the unknown flag first" $
                    fmap fst (read' retired (line <> ["--unknown-flag", "--trace=bogus"]))
                        `shouldBe` Left (BadValue "--unknown-flag" "is not a flag other reads")
                it
                    "Singular's own binary orders the same inputs the same way (with its own names)"
                    $ do
                        let singular = ["registry", "inspect"]
                        singularSays
                            [("SINGULAR_NODE_SOCKET", "x")]
                            (singular <> ["--trace=bogus"])
                            `shouldBe` Left (BadValue "--trace" "is off, what or how")
                        singularSays [] (singular <> ["--unknown-flag", "--trace=bogus"])
                            `shouldBe` Left (BadValue "--unknown-flag" "is not a flag singular reads")
                        singularSays
                            [("SINGULAR_NODE_SOCKET", "x")]
                            (singular <> ["--unknown-flag"])
                            `shouldBe` Left (BadValue "--unknown-flag" "is not a flag singular reads")
        describe
            "the order after the line is read: the sources conflict, the sources, the tracing, then the retired variable (Singular's packaged order)"
            $ do
                let rivalProgram =
                        other
                            { programNodes =
                                [ Runs
                                    ( leaf
                                        { leafShape =
                                            Each
                                                [ OneOf
                                                    [ Needs (standing (valued "--first" "X" "one of two"))
                                                    , Needs (valued "--second" "X" "the other")
                                                    ]
                                                ]
                                        }
                                    )
                                ]
                            }
                    leaf = case programNodes other of
                        Runs l : _ -> l
                        _ -> error "other declares one command"
                    rival =
                        binary
                            { binaryProgram = rivalProgram
                            , binaryValued = binaryValued binary <> ["--first", "--second"]
                            }
                    readRival environment =
                        readInvocationFrom
                            rival
                            Right
                            (const False)
                            (noSources environment)
                    retired = [("OTHER_NODE_SOCKET", "obsolete.socket")]
                it
                    "a setting the environment gives that the line's own choice excludes is refused by name before the tracing is judged"
                    $ do
                        fmap
                            fst
                            (readRival [("SINGULAR_FIRST", "from-env")] ["run", "--second", "x"])
                            `shouldSatisfy` isLeftConfig
                        fmap
                            fst
                            ( readRival
                                [("SINGULAR_FIRST", "from-env")]
                                ["run", "--second", "x", "--trace=bogus"]
                            )
                            `shouldSatisfy` isLeftConfig
                it "the same conflict with a retired variable: the conflict first" $
                    fmap
                        fst
                        ( readRival
                            (retired <> [("SINGULAR_FIRST", "from-env")])
                            ["run", "--second", "x"]
                        )
                        `shouldSatisfy` isLeftConfig
                it
                    "no conflict, an invalid tracing value and a retired variable: the tracing value first, then the variable alone"
                    $ do
                        fmap fst (readRival retired ["run", "--first", "x", "--trace=bogus"])
                            `shouldBe` Left (BadValue "--trace" "is off, what or how")
                        fmap fst (readRival retired ["run", "--first", "x"])
                            `shouldBe` Left (RemovedSetting "OTHER_NODE_SOCKET")
        describe
            "the early boundary: the line is read to find the file, and the file is not loaded for a line that is not read"
            $ do
                it
                    "a line with an unknown flag loads no file: the sources are the environment alone, whatever `--config` names"
                    $ do
                        sources <-
                            loadInvocationSourcesFor
                                binary
                                []
                                ["run", "--config", "does-not-exist.json", "--bogus", "x"]
                        sources `shouldBe` noSources []
                it
                    "a line that is read and names a file that is not there gives a file that cannot be used"
                    $ do
                        sources <-
                            loadInvocationSourcesFor
                                binary
                                []
                                ["run", "--config", "does-not-exist.json"]
                        sourceConfig sources `shouldSatisfy` either (const True) (const False)
        describe "the settings the environment and the file give" $ do
            let line = ["run"]
                fromFile = Right [("koios-url", "from-file")]
            it
                "a standing setting left out of the line is given by the environment"
                $ fmap
                    (rawFlags . fst)
                    (read' [("SINGULAR_KOIOS_URL", "from-env")] line)
                    `shouldBe` Right [("--koios-url", Just "from-env")]
            it
                "the line wins over the environment, and the environment over the file"
                $ do
                    fmap
                        (rawFlags . fst)
                        ( read'
                            [("SINGULAR_KOIOS_URL", "from-env")]
                            (line <> ["--koios-url", "from-line"])
                        )
                        `shouldBe` Right [("--koios-url", Just "from-line")]
                    fmap
                        (rawFlags . fst)
                        (readWith (Sources [("SINGULAR_KOIOS_URL", "from-env")] fromFile) line)
                        `shouldBe` Right [("--koios-url", Just "from-env")]
                    fmap (rawFlags . fst) (readWith (Sources [] fromFile) line)
                        `shouldBe` Right [("--koios-url", Just "from-file")]
            it
                "a file that cannot be used is refused for a command that runs and ignored for a request for help"
                $ do
                    fmap fst (readWith (Sources [] (Left "unreadable")) line)
                        `shouldBe` Left (ConfigRefused "unreadable")
                    readWith (Sources [] (Left "unreadable")) (line <> ["--help"])
                        `shouldSatisfy` isRight

isLeftConfig :: Either CLIError a -> Bool
isLeftConfig = \case
    Left (ConfigRefused _) -> True
    _ -> False

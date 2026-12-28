{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE RecordWildCards #-}

{- |
Module      : Singular.Application.OpenDatum.RefusalSecretsSpec
Description : No refusal of continue's settings repeats a secret part of an address
License     : Apache-2.0

A provider address may carry a user, a password, a query or a fragment, and
any of them may be a secret. These rows put such an address, each part marked,
where it can be given to @open-datum continue@, and run the program as far as
it gets with no chain. Whatever refuses it, the refusal repeats no mark.

One case is not covered: an address given as the vault is printed by the
refusal made while the vault is opened, and a key file is refused the same
way (#925).
-}
module Singular.Application.OpenDatum.RefusalSecretsSpec (spec) where

import Control.Exception (try)
import Control.Monad (forM_, (>=>))
import Control.Tracer (nullTracer)
import Data.ByteString.Char8 qualified as BC
import Data.Char (chr, digitToInt, isHexDigit, toUpper)
import Data.List (isInfixOf, nub)
import Singular.Application.OpenDatum.Command (openDatumVersion)
import Singular.Application.OpenDatum.CommandRunSpec (captured)
import Singular.Application.OpenDatum.Help (openDatumProgram)
import Singular.Application.OpenDatum.Root (runPackagedOpenDatumVia)
import Singular.Application.OpenDatum.Value (openDatumApplication)
import Singular.CLI.Options
    ( Flag (..)
    , Leaf (..)
    , configFlag
    , leafAt
    , shapeFlags
    )
import Singular.CLI.Session (Env (..))
import Singular.CLI.WalletMount (providerFlags, signerFlags)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (stderr)
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

marks :: [String]
marks = ["USERMARK", "PASSMARK", "QUERYMARK", "FRAGMARK"]

marked :: String
marked =
    "https://USERMARK:PASSMARK@example.invalid:9/path?probe=QUERYMARK#FRAGMARK"

addresses :: [String]
addresses =
    [ marked
    , "https://USER%4DARK:12=PASSMARK@example.invalid/path"
    , "http://USERMARK:12/PASSMARK@example.invalid"
    , "USERMARK:PASSMARK@example.invalid"
    ]

unescaped :: String -> String
unescaped = \case
    '%' : high : low : rest
        | isHexDigit high
        , isHexDigit low ->
            chr (16 * digitToInt high + digitToInt low) : unescaped rest
    c : rest -> c : unescaped rest
    [] -> []

found :: String -> [String]
found text =
    [ mark
    | mark <- marks
    , mark `isInfixOf` text || mark `isInfixOf` unescaped text
    ]

showsNoMark :: String -> Expectation
showsNoMark text = found text `shouldBe` []

-- | A chain that fails the row on any use: nothing here gets that far.
noChain :: a -> Env
noChain _ =
    Env
        { envTracer = nullTracer
        , envSigningNotice = \_ -> pure ()
        , envProgram = "open-datum"
        , envSource = "fixture"
        , envReaderReads = \_ _ -> fail "read the chain"
        , envReads = \_ _ -> fail "read the chain"
        , envWrites = \_ _ -> fail "opened a writer"
        }

-- | The status and everything printed by a run of the packaged program.
run :: [(String, String)] -> [String] -> IO (ExitCode, String)
run environment line = do
    (code, out, err) <-
        captured
            ( try
                ( runPackagedOpenDatumVia
                    noChain
                    openDatumApplication
                    (pure (Just stderr))
                    line
                    environment
                )
            )
    pure (either id id code, BC.unpack err <> BC.unpack out)

runHash :: String
runHash = replicate 64 'e'

chain :: [(String, String)]
chain =
    [ ("--koios-url", "http://koios.example/api/v1")
    , ("--network-magic", "42")
    ]

vault :: (String, String)
vault = ("--signing-key-vault", "a.age")

pairs :: [(String, String)] -> [String]
pairs = concatMap (\(name, given) -> [name, given])

-- | The complete line with these settings left out.
lineWithout :: [String] -> [String]
lineWithout given =
    ["continue", runHash]
        <> pairs (filter ((`notElem` given) . fst) (chain <> [vault]))

-- | The settings @continue@ declares, read from the program.
declared :: [Flag]
declared =
    nub
        [ flag
        | Just leaf <-
            [leafAt (openDatumProgram openDatumVersion) ["continue"]]
        , flag <- configFlag : shapeFlags (leafShape leaf)
        ]

-- | The provider and signer settings among them.
shared :: [Flag]
shared =
    filter ((`elem` (providerFlags <> signerFlags)) . flagName) declared

settingValue :: String -> String
settingValue = \case
    "--koios-url" -> "http://koios.example/api/v1"
    "--network-magic" -> "42"
    "--passphrase-fd" -> "3"
    "--vault-identity" -> "alice"
    _ -> "a.file"

data Place
    = OnTheLine
    | InVariable String
    | InTheProgramFile String
    | InTheWalletFile String
    deriving stock (Eq, Show)

placesOf :: Flag -> [Place]
placesOf Flag{..} =
    nub $
        [OnTheLine]
            <> [InVariable variable | Just variable <- [flagEnvironment]]
            <> [InTheProgramFile key | Just key <- [flagConfig]]
            <> [ place
               | flagName `elem` (providerFlags <> signerFlags)
               , flagName `notElem` ["--wallet-config", "--passphrase-fd"]
               , place <-
                    [ InVariable (walletVariable flagName)
                    , InTheWalletFile (drop 2 flagName)
                    ]
               ]
  where
    walletVariable =
        ("CWT_" <>)
            . map (\c -> if c == '-' then '_' else toUpper c)
            . drop 2

withFile :: String -> String -> (FilePath -> IO a) -> IO a
withFile name contents act =
    withSystemTempDirectory "open-datum-refusals" $ \dir -> do
        writeFile (dir </> name) contents
        act (dir </> name)

placed
    :: String
    -> Place
    -> String
    -> IO (ExitCode, String)
placed name place value = case place of
    OnTheLine -> run [] (line <> [name, value])
    InVariable variable -> run [(variable, value)] line
    InTheProgramFile key ->
        withFile
            "singular.json"
            ("{" <> show key <> ": " <> show value <> "}")
            $ \file -> run [] (line <> ["--config", file])
    InTheWalletFile key ->
        withFile "wallet.yaml" (key <> ": " <> show value <> "\n") $
            \file -> run [] (line <> ["--wallet-config", file])
  where
    line = lineWithout [name]

-- | Refused, saying something, and nothing of an address's secret parts.
refusedQuietly :: (ExitCode, String) -> Expectation
refusedQuietly (code, text) = do
    code `shouldNotBe` ExitSuccess
    text `shouldNotBe` ""
    showsNoMark text

-- | The settings whose value is not written as an address here.
leftOut :: [String]
leftOut = ["--receipt", "--signing-key-vault"]

spec :: Spec
spec = describe "a refusal of continue's settings" $ do
    -- the control for every row below: a line with nothing wrong in its
    -- settings gets past them, to the vault that is not there
    it "a complete line reaches the vault" $ do
        (code, text) <- run [] (lineWithout [])
        code `shouldNotBe` ExitSuccess
        text `shouldSatisfy` ("a.age" `isInfixOf`)
    describe "a shared setting given twice is named, and nothing repeated" $
        forM_ (map flagName shared) $ \flag -> do
            let twice given = do
                    (code, text) <- run [] (lineWithout [flag] <> given)
                    code `shouldBe` ExitFailure 2
                    take 1 (lines text)
                        `shouldSatisfy` any
                            ((flag <> " is given twice: give it once") `isInfixOf`)
                    showsNoMark text
            it (flag <> ", apart") $
                twice [flag, settingValue flag, flag, marked]
            it (flag <> ", with =") $
                twice [flag <> "=" <> marked, flag <> "=" <> settingValue flag]
    describe "a marked value in every place a setting can be written" $
        -- left out: a receipt path, where a refused run writes its receipt,
        -- and the vault, whose refusal on opening prints the path (#925)
        forM_ (filter ((`notElem` leftOut) . flagName) declared) $ \flag ->
            forM_ (placesOf flag) $ \place ->
                it (flagName flag <> ", " <> show place) $
                    forM_ addresses $
                        placed (flagName flag) place >=> refusedQuietly
    describe "a flag continue does not take is refused by name"
        $ forM_
            [ "--signing-key"
            , "--wallet-address"
            , "--bundle"
            , "--blueprint"
            , "--state-token"
            , "--registry"
            , "--key"
            , "--holding"
            , "--pending"
            ]
        $ \flag ->
            it flag $
                forM_ addresses $ \address -> do
                    (code, text) <- run [] (lineWithout [] <> [flag, address])
                    code `shouldBe` ExitFailure 2
                    take 1 (lines text) `shouldSatisfy` any (flag `isInfixOf`)
                    showsNoMark text
    describe "an address as a word" $ do
        it "after the bundle hash" $
            forM_ addresses $ \address ->
                run [] (lineWithout [] <> [address]) >>= refusedQuietly
        it "after the bundle hash, written as a flag" $
            forM_ addresses $ \address ->
                run [] (lineWithout [] <> ["--" <> address]) >>= refusedQuietly
        it "in place of the bundle hash" $
            forM_ addresses $ \address ->
                run [] (["continue", address] <> pairs (chain <> [vault]))
                    >>= refusedQuietly
    describe "a program file that cannot be used repeats nothing" $ do
        let unusable contents expected =
                forM_ addresses $ \address ->
                    withFile "singular.json" (contents address) $ \file -> do
                        (code, text) <-
                            run [] (lineWithout [] <> ["--config", file])
                        refusedQuietly (code, text)
                        text `shouldSatisfy` (expected `isInfixOf`)
        it "a key that is no setting" $
            unusable
                (\address -> "{" <> show address <> ": \"x\"}")
                " has no setting "
        it "a value that is no text" $
            unusable
                (\address -> "{\"blueprint\": [" <> show address <> "]}")
                " \"blueprint\" must be text or a number"
        it "a text where an object is wanted" $
            unusable show " must hold one JSON object of settings"
        it "a file that is no JSON" $
            unusable id " is not JSON"

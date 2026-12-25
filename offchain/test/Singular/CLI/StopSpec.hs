{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.StopSpec
Description : What a run that stops after signing says
License     : Apache-2.0

Each case is what the run saw of a bundle, and the whole text a person reads.
-}
module Singular.CLI.StopSpec (spec) where

import Cardano.Crypto.Hash.Class (hashFromBytes)
import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Alonzo.Scripts (AsIx (..), ExUnits (..))
import Cardano.Ledger.Alonzo.TxWits (Redeemers (..))
import Cardano.Ledger.Api.Tx (mkBasicTx, witsTxL)
import Cardano.Ledger.Api.Tx.Body
    ( feeTxBodyL
    , inputsTxBodyL
    , mintTxBodyL
    , mkBasicTxBody
    , vldtTxBodyL
    )
import Cardano.Ledger.Api.Tx.Wits (rdmrsTxWitsL)
import Cardano.Ledger.BaseTypes (StrictMaybe (..), TxIx (..))
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway.Scripts (ConwayPlutusPurpose (..))
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.Plutus.Data (Data (..))
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Slotting.Slot (SlotNo (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle (bodyIdentity)
import Control.Monad (forM_)
import Data.Aeson (object, toJSON, (.=))
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.Map.Strict qualified as Map
import Data.Maybe (fromJust)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Word (Word32, Word64, Word8)
import Lens.Micro ((&), (.~))
import Singular.CLI.Stop
    ( Doubt (..)
    , StopFacts (..)
    , StopMember (..)
    , creationSeeds
    , factsOfReason
    , stopFacts
    , stopLines
    )
import Singular.CLI.Trace (noTraceRequest, tellPerson)
import Singular.Registry.Deployment (renderOutRef)
import Singular.State.Preimage (stateTokenName)
import Singular.State.Records (genesisRedeemer)
import Singular.Testing.Transactions (txIdOfByte)
import System.FilePath ((</>))
import System.IO (IOMode (WriteMode), withFile)
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)

spec :: Spec
spec = describe "Singular.CLI.Stop: what a stop says" $ do
    it
        "nothing sent, a window passed: what was not sent, the last end and \
        \that running again is a new job"
        $ stopLines (facts "not-sent" "not-sent")
            `shouldBe` [ "Not sent by this run:"
                       , "  1/2 publish aa"
                       , "  2/2 create bb"
                       , lastEnd
                       , again
                       ]
    it "warns of a second registry only when the bundle creates one" $
        stopLines (facts "not-sent" "not-sent"){stopSeeds = ["cc#0"]}
            `shouldBe` [ "Not sent by this run:"
                       , "  1/2 publish aa"
                       , "  2/2 create bb"
                       , lastEnd
                       , againCreation
                       ]
    it "a part of a creation landed: what is on the chain and the seed" $
        stopLines (facts "sent" "not-sent"){stopSeeds = ["cc#0"]}
            `shouldBe` [ "Not sent by this run:"
                       , "  2/2 create bb"
                       , onChainOne
                       , "  1/2 publish aa"
                       , lastEnd
                       , againCreation
                       , "The registry's seed is cc#0."
                       , seedAdvice "cc#0"
                       ]
    it "a command that takes no seed is not told to pass one" $ do
        let said =
                stopLines
                    (facts "sent" "not-sent")
                        { stopSeeds = ["cc#0"]
                        , stopTakesSeed = False
                        }
        said `shouldSatisfy` elem "The registry's seed is cc#0."
        said `shouldSatisfy` (not . any (T.isInfixOf "--seed"))
    it "what was found already there is not counted as paid by this run" $
        stopLines (facts "found" "not-sent")
            `shouldBe` [ "Not sent by this run:"
                       , "  2/2 create bb"
                       , foundHeading
                       , "  1/2 publish aa"
                       , lastEnd
                       , again
                       ]
    it "the last end is over the whole bundle, a landed member's included" $
        stopLines (facts "not-sent" "sent") `shouldSatisfy` elem lastEnd
    it
        "the submitter reported every one and the journal could not confirm \
        \it: each is told, and not to run again"
        $ stopLines
            (facts "sent" "found"){stopDoubt = Just CheckDidNotConfirm}
            `shouldBe` doubted
                "The journal could not confirm that result: look these \
                \transactions up."
    it
        "bookkeeping failed after every one was reported: the journal is to \
        \be looked at"
        $ stopLines (facts "sent" "found"){stopDoubt = Just BookkeepingFailed}
            `shouldBe` doubted
                "Bookkeeping failed: look these transactions up, and look at \
                \the journal before relying on it."
    it "something unknown comes first, and no command to send by hand" $ do
        let said = stopLines (facts "sent-unknown" "not-sent"){stopTip = Just 7000}
        take 2 said
            `shouldBe` [ unknownHeading
                       , "  1/2 publish aa"
                       ]
        said `shouldSatisfy` (not . any (T.isInfixOf "singular wallet"))
    it
        "stopped with the tip between the first end and the last: no command \
        \to send, and no moment called safe"
        $ do
            let said = stopLines (facts "not-sent" "not-sent"){stopTip = Just 8050}
            said `shouldSatisfy` (not . any (T.isInfixOf "singular wallet"))
            said `shouldSatisfy` (not . any (T.isInfixOf "safe"))
            said `shouldSatisfy` elem lastEnd
    it "windows open and nothing unknown: how a person signs and sends" $ do
        let said = stopLines (facts "not-sent" "not-sent"){stopTip = Just 7000}
        said
            `shouldSatisfy` elem
                "  singular wallet sign '/s/bundle-1.bundle' \
                \--signing-key-vault <vault> --out <new folder>"
        said
            `shouldSatisfy` elem
                "  singular wallet submit '/s/bundle-1.bundle' --witnesses \
                \<new folder> <node settings> --receipt <new file>"
    it "a path is one word to a shell, whatever it holds" $
        stopLines
            (facts "not-sent" "not-sent")
                { stopTip = Just 7000
                , stopBundle = "/s/a dir/it's.bundle"
                }
            `shouldSatisfy` elem
                "  singular wallet sign '/s/a dir/it'\\''s.bundle' \
                \--signing-key-vault <vault> --out <new folder>"
    it "a path a line cannot show is not written into a command" $ do
        let said =
                stopLines
                    (facts "not-sent" "not-sent")
                        { stopTip = Just 7000
                        , stopBundle = "/s/a\tdir\nname.bundle"
                        }
        said
            `shouldSatisfy` elem
                "  singular wallet sign <bundle.saved> --signing-key-vault \
                \<vault> --out <new folder>"
        said
            `shouldSatisfy` elem
                "The saved bundle's path holds a character a line cannot show: \
                \take <bundle.saved> from the receipt."
        said `shouldSatisfy` (not . any (T.isInfixOf "name.bundle"))
    it
        "a path with a line separator is not written into a command a person \
        \is shown"
        $ forM_ ['\x2028', '\x2029']
        $ \separator -> withSystemTempDirectory "stop" $ \dir -> do
            let said =
                    stopLines
                        (facts "not-sent" "not-sent")
                            { stopTip = Just 7000
                            , stopBundle = "/s/a" <> [separator] <> "b.bundle"
                            }
                file = dir </> "said"
            withFile file WriteMode $ \handle ->
                tellPerson (Just handle) True noTraceRequest (pure said)
            shown <- T.lines . TE.decodeUtf8 <$> BS.readFile file
            shown
                `shouldSatisfy` elem
                    "  singular wallet sign <bundle.saved> --signing-key-vault \
                    \<vault> --out <new folder>"
            shown `shouldSatisfy` (not . any (T.isInfixOf "b.bundle"))
    it "a refusal is named with the ledger's answer" $ do
        let refused = facts "sent" "submission-refused"
            members = case stopMembers refused of
                [a, b] -> [a, b{memberAnswer = Just "BadInputsUTxO"}]
                other -> other
        stopLines refused{stopMembers = members}
            `shouldSatisfy` elem
                "Refused by the ledger: 2/2 create bb: BadInputsUTxO. Signing \
                \again need not cure it."
    it "a time that cannot be read leaves the slot alone" $
        stopLines (facts "not-sent" "not-sent"){stopTime = const Nothing}
            `shouldSatisfy` elem
                "The last validity window ends at slot 8120. Each transaction \
                \must land before its own end. One missing expired transaction \
                \prevents submission of this bundle."
    it "with one end missing, the last is the last finite one" $
        stopLines (ending Nothing (Just 8120))
            `shouldBe` [ "Not sent by this run:"
                       , "  1/2 publish aa"
                       , "  2/2 create bb"
                       , "Transaction 1/2 publish aa names no end."
                       , "The last finite window ends at slot 8120 (14:05 UTC). \
                         \Each transaction with an end must land before its own \
                         \end. One missing expired transaction prevents \
                         \submission of this bundle."
                       , again
                       ]
    it "with no end at all, nothing is said of ends" $
        stopLines (ending Nothing Nothing)
            `shouldBe` [ "Not sent by this run:"
                       , "  1/2 publish aa"
                       , "  2/2 create bb"
                       , "Transaction 1/2 publish aa names no end."
                       , "Transaction 2/2 create bb names no end."
                       , again
                       ]
    it
        "an outcome not seen: the reason at the terminal keeps its facts and \
        \gives no advice to run submit"
        $ do
            let seen =
                    "the transaction aa was accepted and not seen on the chain \
                    \within 600 seconds, the last failed read of the chain: no \
                    \answer; it is not sent again in this run"
                reason =
                    seen
                        <> "; to check it, run submit on the bundle again: it \
                           \finds the transaction if it has landed, and \
                           \otherwise submits the same transaction again, which \
                           \cannot pay twice"
            stopLines (facts "sent-unknown" "not-sent")
                <> ["reason: " <> factsOfReason reason]
                `shouldBe` [ unknownHeading
                           , "  1/2 publish aa"
                           , "Not sent by this run:"
                           , "  2/2 create bb"
                           , lastEnd
                           , again
                           , "reason: " <> seen
                           ]
    it "any other reason is as given, however long" $ do
        let long = T.replicate 5000 "x"
            other = "it is not sent again in this run; check it on the chain"
        factsOfReason long `shouldBe` long
        factsOfReason other `shouldBe` other

    describe "from the submitter's receipt and the saved bodies" $ do
        it "a refusal after a sent part, in the bundle's order" $
            stopLines
                (heard [("sent", Nothing), ("submission-refused", Just "No")])
                `shouldBe` [ "Refused by the ledger: "
                                <> createdAs
                                <> ": No. Signing again need not cure it."
                           , onChainOne
                           , "  " <> publishedAs
                           , lastEnd
                           , againCreation
                           , "The registry's seed is " <> seed <> "."
                           , seedAdvice seed
                           ]
        it "a found part is told apart from a sent one" $
            stopLines (heard [("found", Nothing), ("not-sent", Nothing)])
                `shouldBe` [ "Not sent by this run:"
                           , "  " <> createdAs
                           , foundHeading
                           , "  " <> publishedAs
                           , lastEnd
                           , againCreation
                           , "The registry's seed is " <> seed <> "."
                           , seedAdvice seed
                           ]
        it "an outcome not known" $
            take 2 (stopLines (heard [("sent-unknown", Nothing)]))
                `shouldBe` [unknownHeading, "  " <> publishedAs]
        it "advises the seed only after what may still land is looked up" $
            stopLines (heard [("sent", Nothing), ("sent-unknown", Nothing)])
                `shouldSatisfy` elem
                    ( "While the bundle is pending, a create with the same \
                      \journal stops; after that, and only once you have \
                      \looked up the transactions that may still land, with \
                      \the same scripts, --seed "
                        <> seed
                        <> " keeps the registry's name if your wallet still \
                           \holds that output and other funds pay for what is \
                           \missing."
                    )
        it "a plan refused before anything was sent: every member not sent" $
            stopLines (heard [])
                `shouldBe` [ "Not sent by this run:"
                           , "  " <> publishedAs
                           , "  " <> createdAs
                           , lastEnd
                           , againCreation
                           ]
        it "a creation that landed in part names the seed of its saved body" $
            stopLines (heard [("sent", Nothing), ("not-sent", Nothing)])
                `shouldSatisfy` elem ("The registry's seed is " <> seed <> ".")

    describe "the seed of a creation" $ do
        it "is the output the mint redeemer names, among others it spends" $
            creationSeeds [published, creation (spent 7) (spent 7) (spent 7)]
                `shouldBe` [spent 7]
        it "is found where the state token is not the first policy minted" $
            creationSeeds
                [creationAt 1 [1] (spent 7) (spent 7) (spent 7)]
                `shouldBe` [spent 7]
        it "is none when the redeemer sits at another policy's position" $
            creationSeeds
                [creationAt 0 [1] (spent 7) (spent 7) (spent 7)]
                `shouldBe` []
        it "is none when the named output is not spent" $
            creationSeeds [creation (spent 7) (spent 8) (spent 7)]
                `shouldBe` []
        it "is none when the token minted is another seed's" $
            creationSeeds [creation (spent 7) (spent 7) (spent 8)]
                `shouldBe` []
        it "is none without a creation" $
            creationSeeds [published] `shouldBe` []
        it "is not advised when two bodies could be the creation" $ do
            let both =
                    [ creation (spent 7) (spent 7) (spent 7)
                    , creation (spent 8) (spent 8) (spent 8)
                    ]
            creationSeeds both `shouldBe` [spent 7, spent 8]
            let said =
                    stopLines
                        (facts "sent" "not-sent")
                            { stopSeeds = renderOutRef <$> creationSeeds both
                            }
            said `shouldSatisfy` (not . any (T.isInfixOf "seed"))
            said `shouldSatisfy` elem againCreation

-- | Two members nothing was sent of, with these ends.
ending :: Maybe Word64 -> Maybe Word64 -> StopFacts
ending first second =
    let base = (facts "not-sent" "not-sent"){stopTip = Nothing}
    in  base
            { stopMembers =
                [ member{memberUntil = end}
                | (member, end) <- zip (stopMembers base) [first, second]
                ]
            }

-- | What is said when the submitter and the journal are told apart.
doubted :: Text -> [Text]
doubted last_ =
    [ "Do not run the command again."
    , "The submitter saw these on the chain; their fees are 0.400000 ADA if \
      \their scripts passed, otherwise collateral was taken:"
    , "  1/2 publish aa"
    , foundHeading
    , "  2/2 create bb"
    , last_
    ]

facts :: Text -> Text -> StopFacts
facts first second =
    StopFacts
        { stopMembers =
            [ StopMember "publish" "aa" first Nothing 400_000 (Just 8000)
            , StopMember "create" "bb" second Nothing 410_000 (Just 8120)
            ]
        , stopBundle = "/s/bundle-1.bundle"
        , stopTip = Just 9000
        , stopSeeds = []
        , stopTakesSeed = True
        , stopDoubt = Nothing
        , stopTime = times
        }

times :: Word64 -> Maybe Text
times slot = if slot == 8120 then Just "14:05 UTC" else Nothing

{- | What the run knows from the two bodies and a receipt naming these
outcomes, in the bundle's order.
-}
heard :: [(Text, Maybe Text)] -> StopFacts
heard outcomes =
    stopFacts
        "/s/bundle-1.bundle"
        times
        True
        [("publish", published), ("create", created)]
        [
            ( "submissions"
            , toJSON
                [ object
                    ( ["identity" .= identity body, "how" .= how]
                        <> ["ledgerAnswer" .= answer | Just answer <- [given]]
                    )
                | (body, (how, given)) <- zip [published, created] outcomes
                ]
            )
        ]

published :: ConwayTx
published =
    mkBasicTx $
        mkBasicTxBody
            & inputsTxBodyL .~ Set.singleton (spent 1)
            & feeTxBodyL .~ Coin 400_000
            & vldtTxBodyL .~ ValidityInterval SNothing (SJust (SlotNo 8000))

created :: ConwayTx
created = creation (spent 7) (spent 7) (spent 7)

{- | A creation whose mint redeemer names the first output, which spends the
second beside a lower one, and mints the state token of the third's seed.
-}
creation :: TxIn -> TxIn -> TxIn -> ConwayTx
creation = creationAt 0 []

{- | 'creation' with its redeemer at this position among the minting policies,
beside other policies of one token each. A policy of byte 1 sorts before the
state token's.
-}
creationAt :: Word32 -> [Word8] -> TxIn -> TxIn -> TxIn -> ConwayTx
creationAt position others named taken minted =
    mkBasicTx body
        & witsTxL . rdmrsTxWitsL
            .~ Redeemers
                ( Map.singleton
                    (ConwayMinting (AsIx position))
                    (Data (genesisRedeemer named application), ExUnits 0 0)
                )
  where
    body =
        mkBasicTxBody
            & inputsTxBodyL .~ Set.fromList [spent 2, taken]
            & feeTxBodyL .~ Coin 410_000
            & vldtTxBodyL .~ ValidityInterval SNothing (SJust (SlotNo 8120))
            & mintTxBodyL
                .~ MultiAsset
                    ( Map.fromList $
                        ( policy 3
                        , Map.singleton (stateTokenName minted application) 1
                        )
                            : [ (policy byte, Map.singleton (AssetName "x") 1)
                              | byte <- others
                              ]
                    )
    policy byte =
        PolicyID
            (ScriptHash (fromJust (hashFromBytes (BS.replicate 28 byte))))
    application = BS.replicate 28 4

spent :: Word8 -> TxIn
spent byte = TxIn (txIdOfByte byte) (TxIx 0)

identity :: ConwayTx -> Text
identity = TE.decodeUtf8 . B16.encode . bodyIdentity

publishedAs, createdAs, seed :: Text
publishedAs = "1/2 publish " <> identity published
createdAs = "2/2 create " <> identity created
seed = renderOutRef (spent 7)

lastEnd, again, againCreation :: Text
lastEnd =
    "The last validity window ends at slot 8120 (14:05 UTC). Each transaction \
    \must land before its own end. One missing expired transaction prevents \
    \submission of this bundle."
again =
    "Running the command again is a new job: look up the transactions above \
    \first. It may pay again."
againCreation =
    "Running the command again is a new job: look up the transactions above \
    \first. It may pay again, or make a second registry."

unknownHeading, foundHeading, onChainOne :: Text
unknownHeading =
    "Do not run the command again: these may still land, and waiting for a \
    \slot promises nothing about sending again."
foundHeading = "Found on the chain when checked, not sent by this run:"
onChainOne =
    "On the chain: 1; their fees are 0.400000 ADA if their scripts passed, \
    \otherwise collateral was taken."

seedAdvice :: Text -> Text
seedAdvice ref =
    "While the bundle is pending, a create with the same journal stops; after \
    \that, with the same scripts, --seed "
        <> ref
        <> " keeps the registry's name if your wallet still holds that output \
           \and other funds pay for what is missing."

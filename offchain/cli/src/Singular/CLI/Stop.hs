{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.Stop
Description : What a run that stops after signing says
License     : Apache-2.0

The lines a person reads when a bundle signed from a vault was not all seen
on the chain: what may still land, what was refused, what was not sent, what
is on the chain, what can be done with the saved bundle and what running the
command again means. When the submitter reported every transaction on the
chain and the journal could not confirm it, or bookkeeping failed, what the
submitter reported and what became of the journal are told apart. No moment
is called safe.
-}
module Singular.CLI.Stop
    ( StopMember (..)
    , StopFacts (..)
    , Doubt (..)
    , stopFacts
    , creationSeeds
    , creations
    , stopLines
    , factsOfReason
    , goingOnLines
    , mayStillCreateLines
    , seenCreatingLines
    , Saw (..)
    , Unsettled (..)
    ) where

import Cardano.Ledger.Alonzo.Scripts (AsIx (..))
import Cardano.Ledger.Alonzo.TxWits (Redeemers (..))
import Cardano.Ledger.Api.Scripts.Data (getPlutusData)
import Cardano.Ledger.Api.Tx (bodyTxL, witsTxL)
import Cardano.Ledger.Api.Tx.Body
    ( feeTxBodyL
    , inputsTxBodyL
    , mintTxBodyL
    )
import Cardano.Ledger.Api.Tx.Wits (rdmrsTxWitsL)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway.Scripts (ConwayPlutusPurpose (..))
import Cardano.Ledger.Mary.Value
    ( AssetName
    , MultiAsset (..)
    , PolicyID
    )
import Cardano.Ledger.TxIn (TxIn)
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle (bodyDeadline, bodyIdentity)
import Data.Aeson (Value (..))
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Base16 qualified as B16
import Data.Foldable (toList)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isNothing, listToMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Word (Word64)
import Lens.Micro ((^.))
import Singular.CLI.Budget (adaText)
import Singular.CLI.Trace (onItsLine)
import Singular.Registry.Deployment (renderOutRef)
import Singular.Registry.ProviderAddress (wholeAddress)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.State.Preimage (stateTokenName)
import Singular.State.Records (decodeGenesisRedeemer)

-- | One transaction of the bundle and what the run saw of it.
data StopMember = StopMember
    { memberStep :: Text
    , memberIdentity :: Text
    , memberHow :: Text
    {- ^ the receipt's word: sent, found, sent-unknown, not-sent or
    submission-refused
    -}
    , memberAnswer :: Maybe Text
    , memberFee :: Integer
    , memberUntil :: Maybe Word64
    }
    deriving stock (Eq, Show)

-- | Why what the submitter reported is not what the journal says.
data Doubt
    = -- | the journal's check did not find every transaction
      CheckDidNotConfirm
    | -- | a step of the journal's bookkeeping failed
      BookkeepingFailed
    deriving stock (Eq, Show)

data StopFacts = StopFacts
    { stopMembers :: [StopMember]
    , stopBundle :: FilePath
    , stopTip :: Maybe Word64
    -- ^ the slot of the chain at the last look, when it could be read
    , stopSeeds :: [Text]
    {- ^ the seeds the creations among the bodies name: one for a creation,
    and no seed is advised for any other count
    -}
    , stopTakesSeed :: Bool
    -- ^ the command can be run again with @--seed@
    , stopDoubt :: Maybe Doubt
    {- ^ set when the submitter reported every transaction on the chain and
    the journal does not say the same
    -}
    , stopTime :: Word64 -> Maybe Text
    }

{- | What a stopping run knows of its saved bundle: each transaction with what
the submitter reported for it, and the seed read from the creation among the
bodies, whatever the command's own result names. No tip is read and nothing
is in doubt until the caller says so.
-}
stopFacts
    :: FilePath
    -> (Word64 -> Maybe Text)
    -> Bool
    -- ^ whether the command takes @--seed@
    -> [(Text, ConwayTx)]
    -> [(Text, Value)]
    -- ^ the fields of the submitter's receipt
    -> StopFacts
stopFacts bundle time takesSeed members reported =
    StopFacts
        { stopMembers = membersSeen members reported
        , stopBundle = bundle
        , stopTip = Nothing
        , stopSeeds = renderOutRef <$> creationSeeds (snd <$> members)
        , stopTakesSeed = takesSeed
        , stopDoubt = Nothing
        , stopTime = time
        }

{- | The seed of every creation among these bodies. The shape alone does not
say which policy is a registry's state policy, so a caller that finds more
than one has no seed to name.
-}
creationSeeds :: [ConwayTx] -> [TxIn]
creationSeeds bodies = [seed | (_, seed, _) <- creations bodies]

{- | Every creation among these bodies: the policy that mints it, the seed a
mint redeemer of that policy names as a genesis and which the same body
spends, and the name of the state token it mints under it.
-}
creations :: [ConwayTx] -> [(PolicyID, TxIn, AssetName)]
creations bodies =
    [ (policy, seed, stateTokenName seed application)
    | body <- bodies
    , let MultiAsset minted = body ^. bodyTxL . mintTxBodyL
          Redeemers declared = body ^. witsTxL . rdmrsTxWitsL
    , (position, (policy, names)) <- zip [0 ..] (Map.toList minted)
    , Just (datum, _) <-
        [Map.lookup (ConwayMinting (AsIx position)) declared]
    , Just (seed, application) <-
        [decodeGenesisRedeemer (getPlutusData datum)]
    , Set.member seed (body ^. bodyTxL . inputsTxBodyL)
    , Map.lookup (stateTokenName seed application) names == Just 1
    ]

{- | The members of a bundle, in its order, each with what the submitter
reported for it. A transaction it reported nothing for was not sent.
-}
membersSeen :: [(Text, ConwayTx)] -> [(Text, Value)] -> [StopMember]
membersSeen members fields =
    [ member step body
    | (step, body) <- members
    ]
  where
    entries =
        [ (identity, entry)
        | ("submissions", Array reported) <- fields
        , Object entry <- toList reported
        , Just (String identity) <- [KeyMap.lookup "identity" entry]
        ]
    member step body =
        let identity = TE.decodeUtf8 (B16.encode (bodyIdentity body))
            said key =
                listToMaybe
                    [ text
                    | Just entry <- [lookup identity entries]
                    , Just (String text) <- [KeyMap.lookup key entry]
                    ]
            Coin fee = body ^. bodyTxL . feeTxBodyL
        in  StopMember
                { memberStep = step
                , memberIdentity = identity
                , memberHow = fromMaybe "not-sent" (said "how")
                , memberAnswer = said "ledgerAnswer"
                , memberFee = fee
                , memberUntil = bodyDeadline body
                }

stopLines :: StopFacts -> [Text]
stopLines facts = case stopDoubt facts of
    Just doubt ->
        concat
            [ ["Do not run the command again."]
            , submitted
            , found
            , [doubted doubt]
            ]
    Nothing ->
        concat
            [unknown, refused, unsent, onChain, found, byHand, again, seed]
  where
    members = stopMembers facts
    total = T.pack (show (length members))
    numbered = zip [1 :: Int ..] members
    named (position, member) =
        T.pack (show position)
            <> "/"
            <> total
            <> " "
            <> memberStep member
            <> " "
            <> memberIdentity member
    listed = map (("  " <>) . named)
    those how = [entry | entry@(_, member) <- numbered, memberHow member == how]
    landed member = memberHow member `elem` ["sent", "found"]
    missing = [entry | entry@(_, member) <- numbered, not (landed member)]

    unknown = case those "sent-unknown" of
        [] -> []
        these ->
            "Do not run the command again: these may still land, and waiting \
            \for a slot promises nothing about sending again."
                : listed these

    refused =
        [ "Refused by the ledger: "
            <> named entry
            <> foldMap ((": " <>) . bounded 400) (memberAnswer (snd entry))
            <> ". Signing again need not cure it."
        | entry <- those "submission-refused"
        ]

    unsent = case those "not-sent" of
        [] -> []
        these -> "Not sent by this run:" : listed these

    paid these =
        adaText (sum (map (memberFee . snd) these))
            <> " if their scripts passed, otherwise collateral was taken"

    onChain = case those "sent" of
        [] -> []
        these ->
            ( "On the chain: "
                <> T.pack (show (length these))
                <> "; their fees are "
                <> paid these
                <> "."
            )
                : listed these

    submitted = case those "sent" of
        [] -> []
        these ->
            ( "The submitter saw these on the chain; their fees are "
                <> paid these
                <> ":"
            )
                : listed these

    doubted = \case
        CheckDidNotConfirm ->
            "The journal could not confirm that result: look these \
            \transactions up."
        BookkeepingFailed ->
            "Bookkeeping failed: look these transactions up, and look at the \
            \journal before relying on it."

    found = case those "found" of
        [] -> []
        these ->
            "Found on the chain when checked, not sent by this run:"
                : listed these

    -- no known upper bound has passed for a transaction still to send
    open = case stopTip facts of
        Nothing -> False
        Just tip ->
            all (maybe True (> tip) . memberUntil . snd) missing

    byHand
        | open && not (null missing) && null (those "sent-unknown") =
            [ "A person may sign the saved bundle and send it, from this \
              \directory and network (add --vault-identity if you chose one):"
            , "  singular wallet sign "
                <> savedPath
                <> " --signing-key-vault <vault> --out <new folder>"
            , "  singular wallet submit "
                <> savedPath
                <> " --witnesses <new folder> <node settings> --receipt <new file>"
            , "These leave signatures on disk. They send what the chain lacks \
              \and may still fail at a missing transaction. They write neither \
              \the command's files nor its journal."
            ]
                <> [ "The saved bundle's path holds a character a line cannot \
                     \show: take <bundle.saved> from the receipt."
                   | unshowable
                   ]
        | otherwise = []

    -- over the whole saved bundle, a landed transaction's end included
    again =
        [ "Transaction " <> named entry <> " names no end."
        | entry <- numbered
        , Nothing <- [memberUntil (snd entry)]
        ]
            <> lastWindow
            <> [ "Running the command again is a new job: look up the \
                 \transactions above first. It may pay again"
                    <> ( if null (stopSeeds facts)
                            then "."
                            else ", or make a second registry."
                       )
               ]

    -- the ends of the whole bundle: none to speak of, all of them, or only
    -- some of its transactions'
    lastWindow =
        case [slot | member <- members, Just slot <- [memberUntil member]] of
            [] -> []
            slots ->
                let end = maximum slots
                    every = length slots == length members
                in  [ "The last "
                        <> (if every then "validity" else "finite")
                        <> " window ends at slot "
                        <> T.pack (show end)
                        <> foldMap
                            (\at -> " (" <> at <> ")")
                            (stopTime facts end)
                        <> ". "
                        <> ( if every
                                then
                                    "Each transaction must land before its own \
                                    \end."
                                else
                                    "Each transaction with an end must land \
                                    \before its own end."
                           )
                        <> " One missing expired transaction prevents \
                           \submission of this bundle."
                    ]

    seed = case stopSeeds facts of
        [ref]
            | any (landed . snd) numbered && not (null missing) ->
                ("The registry's seed is " <> ref <> ".")
                    : [ "While the bundle is pending, a create with the same \
                        \journal stops; after that, "
                            <> looked
                            <> "with the same scripts, --seed "
                            <> ref
                            <> " keeps the registry's name if your wallet still \
                               \holds that output and other funds pay for what is \
                               \missing."
                      | stopTakesSeed facts
                      ]
        _ -> []

    -- what may still land is looked up before anything is created again
    looked
        | null (those "sent-unknown") = ""
        | otherwise =
            "and only once you have looked up the transactions that may still \
            \land, "

    unshowable = isNothing (oneWord (stopBundle facts))
    savedPath = fromMaybe "<bundle.saved>" (oneWord (stopBundle facts))

{- | A text quoted as one word to a shell. 'Nothing' when a line cannot show
one of its characters: it would be printed as other characters and name
another thing.
-}
oneWord :: String -> Maybe Text
oneWord given
    | onItsLine text /= text = Nothing
    | otherwise = Just ("'" <> T.replace "'" "'\\''" text <> "'")
  where
    text = T.pack given

{- | The lines that name the command going on with a saved run, said after
everything else a stop says: the program's own words, the whole hash of the
bundle, and the provider and state folder this run used. The vault is left
for the person to name.
-}
goingOnLines
    :: Text
    -- ^ the words of the program, as @singular registry@
    -> Text
    -- ^ the hash of the saved bundle
    -> ProviderSettings
    -> FilePath
    -- ^ the state folder of the run
    -> [Text]
goingOnLines program hash provider root =
    [ "To check what the chain still lacks of this saved run and send it if \
      \it can still go through, use the vault that signed it (add \
      \--vault-identity if you chose one)."
    , "Put your own value where there are < >:"
    , "  "
        <> T.unwords
            ( [program, "continue", hash, "--signing-key-vault", "<vault>"]
                <> providerWords provider
                <> ["--state-dir", word "<state folder>" root]
            )
    ]

{- | The settings of this provider as words of a command line a person can
type: an address with a part that is never shown, or a name that is no one
word, is left for the person.
-}
providerWords :: ProviderSettings -> [Text]
providerWords provider =
    [ "--koios-url"
    , maybe
        "<address>"
        (word "<address>")
        (wholeAddress (providerUrl provider))
    , "--network-magic"
    , T.pack (show (providerMagic provider))
    ]
        <> concat
            [ ["--koios-token-file", word "<token file>" file]
            | Just file <- [providerTokenFile provider]
            ]
        <> concat
            [ ["--network-time", word "<time folder>" folder]
            | Just folder <- [providerTimeDirectory provider]
            ]

-- | The name as one word of a command line, or what stands for it.
word :: Text -> String -> Text
word placeholder = fromMaybe placeholder . oneWord

-- | What is known of a creation handed over whose outcome is not known.
data Unsettled = Unsettled
    { unsettledToken :: Text
    -- ^ the registry, as its state token
    , unsettledSaw :: Saw
    -- ^ what the run saw of the transaction's window
    , unsettledSeed :: Maybe Text
    -- ^ the one seed its body names, when there is exactly one
    , unsettledSeedGiven :: Bool
    -- ^ the command was run with that seed
    , unsettledLook :: Maybe ProviderSettings
    {- ^ the settings to look with, where the program's inspect answers for
    this contract
    -}
    }

-- | What a run saw of a transaction it handed over and did not see land.
data Saw
    = -- | it can still land, until then
      MayStillLand Text
    | -- | its window closed then, and nothing is known of it
      ClosedUnknown Text
    | -- | its window closed and the chain did not show it
      ClosedWithout

{- | What a person reads when the transaction that creates a registry was
handed over and it is not known whether it landed, or its window closed with
the chain not showing it. The chain lets a creation through only if it spends
its seed, and the registry's name is made from the seed: run again with the
same seed there is at most one registry, and run again without it there can
be two. No answer of a look shows that there is no registry.
-}
mayStillCreateLines
    :: Text
    -- ^ the words of the program, as @singular registry@
    -> Unsettled
    -> [Text]
mayStillCreateLines program u = case unsettledSaw u of
    MayStillLand time ->
        looking
            ( "it may still create, or may already have created, the \
              \registry "
                <> token
                <> "; it can land until "
                <> time
            )
    ClosedUnknown time ->
        looking
            ( "it may already have landed and created the registry "
                <> token
                <> "; its window closed at "
                <> time
            )
    ClosedWithout ->
        ( "when its window closed, the chain did not show the creation of \
          \the registry "
            <> token
        )
            : maybe
                [noSeed]
                (again "to run it again")
                (unsettledSeed u)
  where
    looking outcome =
        [outcome, warning]
            <> lookLines program token (unsettledLook u)
            <> maybe [] withSeed (unsettledSeed u)
    token = unsettledToken u
    warning = case unsettledSeed u of
        Nothing -> noSeed
        Just seed
            | unsettledSeedGiven u ->
                "run this command again only with --seed "
                    <> seed
                    <> ", as it has: without that seed it can create a second \
                       \registry"
            | otherwise ->
                "do not run this command again as it was: without --seed "
                    <> seed
                    <> " it can create a second registry"
    withSeed seed =
        ("The registry's seed is " <> seed <> ".")
            : again "to try again safely" seed
    again how seed =
        [ how
            <> ": the same command, with the same scripts and --seed "
            <> seed
            <> (if unsettledSeedGiven u then " as you gave it" else "")
            <> ". It can only create this same registry."
        , "if it is refused because the seed \"is not an unspent output\" of \
          \the wallet, that shows neither that the registry is there nor that \
          \it is not: the first transaction may have spent it, with or without \
          \making the registry, so look for the registry, and do not take \
          \another seed because of that refusal alone"
        ]

{- | What a person reads when the transaction that creates a registry was seen
in a block and the command then stopped. A block can hold a transaction whose
scripts failed: it makes no registry and takes its collateral, which can be
the seed. So these lines claim nothing about the registry, give the one way to
run again, and do not read a refusal of the seed as an answer.
-}
seenCreatingLines
    :: Text
    -- ^ the words of the program
    -> Text
    -- ^ the registry, as its state token
    -> Maybe Text
    -- ^ the one seed its body names, when there is exactly one
    -> Bool
    -- ^ the command was run with that seed
    -> Maybe ProviderSettings
    -- ^ the settings to look with, where the program's inspect answers
    -> [Text]
seenCreatingLines program token seed given look =
    [ "the transaction that creates the registry "
        <> token
        <> " was seen in a block; the command stopped after that"
    , "a transaction in a block does not by itself show that the registry \
      \was made: look for it"
    ]
        <> lookLines program token look
        <> [maybe noSeed again seed]
  where
    again named =
        "if it has to be run again: only the same command, with the same \
        \scripts and --seed "
            <> named
            <> (if given then " as you gave it" else "")
            <> ". If the registry is there, that is refused; a refusal does \
               \not by itself show that it is there, or that it is not."

-- | What is said where the body names no one seed.
noSeed :: Text
noSeed = "do not run this command again: it can create a second registry"

{- | How to look for a registry: the program's inspect where it answers for
this contract, the token on the chain where it does not.
-}
lookLines :: Text -> Text -> Maybe ProviderSettings -> [Text]
lookLines program token = maybe elsewhere withInspect
  where
    elsewhere =
        [ "to look, find the token "
            <> token
            <> " on the chain: "
            <> program
            <> " inspect does not answer for this contract"
        , "found: the chain holds the token. The registry is there, do not run \
          \it again"
        , "anything else, an empty answer included, shows nothing: it is not \
          \proof that the registry is not there"
        ]
    withInspect provider =
        let command = inspectCommand program token provider
        in  ownValues command
                <> [ "look first: " <> command
                   , "found: the answer has a \"State output\" line. The \
                     \registry is there, do not run it again \
                     \(\"never-registered\" is said of the key 00, not of the \
                     \registry)"
                   , "anything else, \"locator was not found\" included, shows \
                     \nothing: it is not proof that the registry is not there"
                   ]

-- | The inspect of a registry: any key will do, it is read for the registry.
inspectCommand :: Text -> Text -> ProviderSettings -> Text
inspectCommand program token provider =
    T.unwords $
        [program, "inspect", "--state-token", token]
            <> providerWords provider
            <> ["--key-hex", "00"]

-- | The line said first when a command holds a value this run cannot spell.
ownValues :: Text -> [Text]
ownValues command =
    [ "Put your own value where there are < >:"
    | T.any (== '<') command
    ]

{- | A reason as a person at the terminal reads it. The wallet's reason for a
transaction accepted and not seen on the chain in time ends by advising submit
again, which the command does not ask of a person: that ending of that reason
is left out, and every other text is as given. The receipt keeps the whole
reason.
-}
factsOfReason :: Text -> Text
factsOfReason why
    | " was accepted and not seen on the chain within " `T.isInfixOf` why
    , Just facts <- T.stripSuffix advice why =
        facts
    | otherwise = why
  where
    advice =
        "; to check it, run submit on the bundle again: it finds the \
        \transaction if it has landed, and otherwise submits the same \
        \transaction again, which cannot pay twice"

-- | A text cut after this many characters.
bounded :: Int -> Text -> Text
bounded most text
    | T.length text > most = T.take most text <> "…"
    | otherwise = text

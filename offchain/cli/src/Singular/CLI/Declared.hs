{- |
Module      : Singular.CLI.Declared
Description : The settings both programs share, declared once
License     : Apache-2.0

Every flag the programs built on "Singular.CLI.Options" read in common, with its metavariable, its
description and its default, and the groups they travel in: the node, the
signer, the tracing controls. A program's declaration uses these so the same
flag reads the same in every command's help, and its words change in one
place.
-}
module Singular.CLI.Declared
    ( -- * Shared flags
      stateDir
    , blueprint
    , holding
    , stateToken
    , registry
    , stateTokenVariable
    , koiosUrl
    , walletConfig
    , networkMagic
    , koiosTokenFile
    , networkTime
    , signingKeyVault
    , vaultIdentity
    , passphraseFd
    , walletAddress
    , bundle
    , signingKey
    , payloadSchema
    , receipt
    , confirmTimeout
    , fundInput
    , maxOutlay
    , seed
    , preview
    , saveStateToken
    , processTime
    , retractTime
    , keyText
    , keyHex
    , outputsAt
    , reconcileAddress
    , previewAddress
    , traceLevel
    , traceTo
    , traceFormat

      -- * Groups
    , nodeShape
    , registryNodeShape
    , registryShape
    , signerShape
    , tracingShape
    , keyShape
    , writeShape
    , spendingShape

      -- * Commands of both programs
    , continueLeaf

      -- * Words shared by the commands
    , signerParagraph
    , previewParagraph
    , exitStatuses
    , preprodExample
    , preprodUrlExample
    , environmentLog
    , environmentState
    , environmentPassphrase
    ) where

import Cardano.Wallet.Tools.Wallet.Passphrase
    ( passphraseVariable
    , publicNetworks
    )
import Data.List (intercalate)

import Singular.CLI.Options
    ( Flag (..)
    , Leaf (..)
    , Node (..)
    , Shape (..)
    , shared
    , standing
    , switch'
    , valued
    )

-- | The variable that names the registry when @--state-token@ is absent.
stateTokenVariable :: String
stateTokenVariable = "SINGULAR_STATE_TOKEN"

stateDir :: Flag
stateDir =
    standing
        ( valued
            "--state-dir"
            "DIR"
            "Keep the journal and submissions under DIR."
        )
            { flagDefault = Just "the per-user state directory"
            }

blueprint :: Flag
blueprint =
    standing
        ( valued
            "--blueprint"
            "FILE"
            "The compiled validators (plutus.json) of the release."
        )

-- | The live holding a controller chooses to spend.
holding :: Flag
holding =
    valued
        "--holding"
        "TXID#IX"
        "The live holding to update or terminate, as its transaction printed it; none is chosen for you."

stateToken :: Flag
stateToken =
    standing
        ( valued
            "--state-token"
            "POLICY.NAME"
            "The registry to act on: its state token, policy and name in hex, as create prints it."
        )

registry :: Flag
registry =
    standing
        ( valued
            "--registry"
            "ADDRESS"
            "The registry to act on: its address, as create prints it. The address holds the state token and the network, so a command given it needs no --state-token; the network is still the network setting, and an address on another network is refused."
        )

koiosUrl :: Flag
koiosUrl =
    shared
        ( valued
            "--koios-url"
            "URL"
            "Base URL of the Koios API used to read the chain and to submit."
        )

networkMagic :: Flag
networkMagic =
    shared
        ( valued
            "--network-magic"
            "N"
            "The network: 1 for preprod, 42 for the generated development network."
        )

koiosTokenFile :: Flag
koiosTokenFile =
    shared
        ( valued
            "--koios-token-file"
            "FILE"
            "File holding a Koios bearer token; its contents are never printed."
        )

networkTime :: Flag
networkTime =
    shared
        ( valued
            "--network-time"
            "DIR"
            "Directory with the pinned time-manifest.json, shelley-genesis.json and era-history.cbor."
        )
            { flagDefault = Just "the preprod recording packaged with the program"
            }

-- | The wallet configuration file the shared settings are read from.
walletConfig :: Flag
walletConfig =
    ( shared
        ( valued
            "--wallet-config"
            "FILE"
            "The wallet configuration file the network, provider and vault settings are read from."
        )
    )
        { flagEnvironment = Just "CWT_CONFIG_FILE"
        , flagDefault = Just "$XDG_CONFIG_HOME/cwt/config.yaml"
        }

signingKeyVault :: Flag
signingKeyVault =
    shared
        ( valued
            "--signing-key-vault"
            "FILE"
            "Signer, recommended route: sign from this encrypted wallet vault, a setting of the wallet library."
        )

vaultIdentity :: Flag
vaultIdentity =
    shared
        ( valued
            "--vault-identity"
            "LABEL"
            "The identity to sign with, in a vault that holds several."
        )

passphraseFd :: Flag
passphraseFd =
    ( valued
        "--passphrase-fd"
        "N"
        "Read the vault passphrase, one line, from this inherited file descriptor; it wins over CWT_PASSPHRASE."
    )
        { flagDefault =
            Just
                "CWT_PASSPHRASE on a development network, else ask on the terminal with the echo off"
        }

walletAddress :: Flag
walletAddress =
    valued
        "--wallet-address"
        "ADDR"
        "Signer, external route: stage the run for a signer at this address; goes with --bundle."

bundle :: Flag
bundle =
    valued
        "--bundle"
        "FILE"
        "Signer, external route: the new file the unsigned transactions are written to; goes with --wallet-address."

signingKey :: Flag
signingKey =
    shared
        ( valued
            "--signing-key"
            "FILE"
            "Signer, supported route: sign with this payment key file, a setting of the wallet library. The vault is recommended."
        )

payloadSchema :: Flag
payloadSchema =
    ( valued
        "--payload-schema"
        "plain|detailed"
        "The form the payload file is written in. plain: ordinary JSON, mapped to Plutus data by the table in the documentation. detailed: the schema that writes any Plutus data exactly."
    )
        { flagDefault = Just "plain"
        }

receipt :: Flag
receipt =
    valued "--receipt" "FILE" "Also write the JSON receipt to FILE."

confirmTimeout :: Flag
confirmTimeout =
    ( valued
        "--confirm-timeout"
        "SECONDS"
        "How long each submission may take to confirm; past it the command stops, journalled, and never resubmits."
    )
        { flagDefault = Just "600"
        }

{- | The same limit as 'confirmTimeout', said for @continue@, which looks
before it hands a transaction over again.
-}
continueConfirmTimeout :: Flag
continueConfirmTimeout =
    confirmTimeout
        { flagHelp =
            "How long each send may take to be seen on the chain; past it the command stops. Nothing is sent again by itself: the same command run again looks for it first and may hand over the same transaction again."
        }

{- | The vault as @continue@ takes it: the only signer it has, and the one
of the run.
-}
continueSigningKeyVault :: Flag
continueSigningKeyVault =
    signingKeyVault
        { flagHelp =
            "The signer: the encrypted wallet vault that holds the payment key of that run."
        }

-- | How @continue@ ends: the exits it has, and no other.
continueExits :: [String]
continueExits =
    [ "On a terminal it prints a short summary and the path of the receipt;"
    , "with standard output redirected it prints the receipt as JSON."
    , "--receipt FILE writes it to that file, at a terminal in place of a private"
    , "file under the state directory."
    , "Exit status 0 when the whole run is on the chain with successful scripts,"
    , "2 for a command line it refused, 10 refused before anything was sent,"
    , "11 refused by the ledger, 12 a read failed, 15 stopped before the run was"
    , "complete, with something of it out or one that cannot be sent now, or with"
    , "everything on the chain and a journal that could not be written,"
    , "16 another run holds this folder."
    ]

fundInput :: Flag
fundInput =
    valued
        "--fund-input"
        "TXID#IX"
        "The wallet output that funds and collateralises the transaction."

maxOutlay :: Flag
maxOutlay =
    valued
        "--max-outlay"
        "LOVELACE"
        "The most the command may spend from the wallet; past it nothing is signed."

seed :: Flag
seed =
    ( valued
        "--seed"
        "TXID#IX"
        "The wallet output the registry is booted from; it fixes the registry's identity."
    )
        { flagDefault = Just "your largest ada-only output"
        }

preview :: Flag
preview =
    switch'
        "--preview"
        "Build and measure what would be submitted and print it; sign, submit and journal nothing."

-- | The switch that has create keep the registry's name in the settings file.
saveStateToken :: Flag
saveStateToken =
    switch'
        "--save-state-token"
        "After a create that succeeds, keep the new registry's state token as the key state-token of the settings file (--config, SINGULAR_CONFIG, else singular.json in the working directory), so the commands after it need no --state-token. Refused with --preview and with --wallet-address and --bundle."

processTime :: Flag
processTime =
    ( valued
        "--process-time"
        "MS"
        "How long a booked request may wait for its fold, in milliseconds; fixed for the life of the registry."
    )
        { flagDefault = Just "600000, ten minutes"
        }

retractTime :: Flag
retractTime =
    ( valued
        "--retract-time"
        "MS"
        "How long the owner may reclaim a request after its processing deadline, in milliseconds; fixed for the life of the registry."
    )
        { flagDefault = Just "300000, five minutes"
        }

keyText :: Flag
keyText =
    valued
        "--key"
        "KEY"
        "The registry key as text, its UTF-8 bytes (1 to 32); give this or --key-hex."

keyHex :: Flag
keyHex =
    valued
        "--key-hex"
        "HEX"
        "The registry key as base16 bytes (1 to 32), for a key that is not text; give this or --key."

outputsAt :: Flag
outputsAt =
    valued
        "--outputs-at"
        "ADDR"
        "Also list the outputs at this public address, read from the provider."

reconcileAddress :: Flag
reconcileAddress =
    valued
        "--wallet-address"
        "ADDR"
        "Your public address: reconcile that wallet's journal as a write would. Without it the read is stateless."

previewAddress :: Flag
previewAddress =
    valued
        "--wallet-address"
        "ADDR"
        "Your public address, in place of a signing key, for the preview."

traceLevel :: Flag
traceLevel =
    standing
        ( valued
            "--trace"
            "LEVEL"
            "How much to narrate: off, what (protocol steps) or how (also their mechanics)."
        )
            { flagDefault =
                Just "what and a line per key-file send on a terminal, else off"
            }

traceTo :: Flag
traceTo =
    standing
        ( valued
            "--trace-to"
            "SINK"
            "Where the narration goes: stderr or file:PATH; repeat for several."
        )
            { flagDefault = Just "stderr"
            }

traceFormat :: Flag
traceFormat =
    standing
        ( valued
            "--trace-format"
            "FORMAT"
            "The format of the narration: text for a person, json for a program."
        )
            { flagDefault = Just "text on standard error, json in a file"
            }

-- | The Koios node every chain-reading command names.
nodeShape :: Shape
nodeShape =
    Each
        [ Needs koiosUrl
        , Needs networkMagic
        , Takes koiosTokenFile
        , Takes networkTime
        , Takes walletConfig
        ]

{- | What names the registry a command acts on: its address, or its state token
with the network. A line may give both, and they must agree.
-}
registryShape :: Shape
registryShape = Each [Takes registry, Takes stateToken]

{- | The Koios node a command that takes a registry names: the network is the
network setting; the registry's address is checked against it.
-}
registryNodeShape :: Shape
registryNodeShape =
    Each
        [ Needs koiosUrl
        , Needs networkMagic
        , Takes koiosTokenFile
        , Takes networkTime
        , Takes walletConfig
        ]

{- | The signers of a write, the recommended route (the vault) first and the
key file, a supported signer, last.
-}
signerShape :: Shape
signerShape =
    OneOf
        [ Each [Needs signingKeyVault, Takes vaultIdentity, Takes passphraseFd]
        , Each [Needs walletAddress, Needs bundle]
        , Needs signingKey
        ]

-- | The tracing controls every command takes.
tracingShape :: Shape
tracingShape =
    Each [Takes traceLevel, Takes traceTo, Takes traceFormat]

-- | A registry key, named once, as text or as hex.
keyShape :: Shape
keyShape = OneOf [Needs keyText, Needs keyHex]

-- | What a write names to sign and to leave a receipt: one signer, how long to wait, where to write the receipt.
writeShape :: Shape
writeShape =
    Each [signerShape, Takes confirmTimeout, Takes receipt]

-- | The spending limits of a write.
spendingShape :: Shape
spendingShape = Each [Takes fundInput, Takes maxOutlay]

signerParagraph :: String
signerParagraph =
    "A write is signed by exactly one signer: --signing-key-vault (the recommended route), \
    \--wallet-address with --bundle (written for an external signer, ending \
    \as waiting-for-signatures), or --signing-key (a key file, a supported signer). \
    \Naming two is refused."

previewParagraph :: String
previewParagraph =
    "With --preview it names the caller by --wallet-address instead of a \
    \signing key, builds and measures what it would submit, prints it, and \
    \signs, submits and journals nothing."

-- | How a command that runs ends.
exitStatuses :: [String]
exitStatuses =
    [ "Prints one JSON receipt on standard output (--receipt also writes it)."
    , "Exit status 0 on success, 2 for a command line it refused, otherwise the"
    , "outcome class the receipt names: 10 refused before anything was sent,"
    , "11 refused by the ledger, 12 node unavailable, 13 timeout, 14 stale state,"
    , "15 partial, 16 another writer, 17 proof missing, 18 proof inconsistent,"
    , "19 waiting for signatures."
    ]

-- | The Koios URL and network the examples use.
preprodExample :: String
preprodExample =
    "--koios-url https://preprod.koios.rest/api/v1 --network-magic 1"

-- | The Koios URL and network the examples of a command given a registry address use.
preprodUrlExample :: String
preprodUrlExample = preprodExample

environmentLog :: (String, String)
environmentLog =
    ( "SINGULAR_LOG"
    , "A file the protocol phases are appended to, one line each."
    )

environmentState :: (String, String)
environmentState =
    ( "XDG_STATE_HOME"
    , "Where the per-user state directory lives (else $HOME/.local/state), under singular/."
    )

{- | The variable a vault's passphrase may come from, with the networks that
refuse it, listed from the code that refuses them.
-}
environmentPassphrase :: (String, String)
environmentPassphrase =
    ( passphraseVariable
    , "The vault passphrase, for a development network only: a command on "
        <> named
        <> " refuses it. --passphrase-fd wins over it, and a value that is empty is refused."
    )
  where
    named = case reverse
        [name <> " (" <> show magic <> ")" | (name, magic) <- publicNetworks] of
        [] -> "no public network"
        [one] -> one
        final : before -> intercalate ", " (reverse before) <> " or " <> final

{- | @continue@, under the words of the program that mounts it: a run saved as
a bundle, gone on with by the vault that signed for it.
-}
continueLeaf :: String -> Node
continueLeaf command =
    Runs
        Leaf
            { leafName = "continue"
            , leafSummary = "Send what is left of a saved run that stopped"
            , leafDescription =
                [ "A run signed from a vault builds every transaction and saves them together, unsigned, before it sends the first one. When it stops part way, this command sends what the chain still lacks of that saved run, and nothing else: nothing is built anew, and the result fields and files of the first command are not made again."
                , "Before the first signature, on a terminal and without a trace option, it prints the list it will send, with the fees and, when it can be read, the time the first of them expires. It looks at the chain again before each send, and once more before it says it succeeded. A transaction counts as done only when the chain shows it with successful scripts."
                , "It sends nothing more once one still to be sent can be seen not to go through: its time is over or ends before its turn can come, something it needs is spent, or it is on the chain with failed scripts or with no script result shown. Only the transaction whose turn it is waits for its time to begin. When the time of one still missing is over, it only reports what landed and what did not. After a run that cannot go on, wait until the chain has passed the last window of what is missing, then look whether the work is already done, and only if it is not run the original command again, for a creation only with --seed and the first creation's seed, or a second registry can be made: continue builds nothing."
                , "It takes the whole hash of the bundle, as the stopped run named it, and a vault with the payment key of that run, on the same network."
                ]
            , leafShape =
                Each
                    [ Takes stateDir
                    , nodeShape
                    , Needs continueSigningKeyVault
                    , Takes vaultIdentity
                    , Takes passphraseFd
                    , Takes continueConfirmTimeout
                    , Takes receipt
                    , tracingShape
                    ]
            , leafWord =
                Just ("BUNDLE_HASH", "The whole hash of the saved bundle.")
            , leafEnvironment =
                [environmentLog, environmentState, environmentPassphrase]
            , leafExamples =
                [ command <> " continue <bundle hash> \\"
                , "    " <> preprodExample <> " \\"
                , "    --signing-key-vault alice.vault"
                ]
            , leafNotes = continueExits
            }

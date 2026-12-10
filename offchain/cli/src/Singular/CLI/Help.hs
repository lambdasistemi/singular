{- |
Module      : Singular.CLI.Help
Description : The @singular@ program, declared once for its help and completion
License     : Apache-2.0

Every command of @singular@, what it does, which settings it takes and one
example for each command that writes. The overview, each command's help page,
the usage line a refusal shows and the shell completion are generated from
this declaration by "Singular.CLI.Options".
-}
module Singular.CLI.Help
    ( singularProgram
    , singularHelp
    , singularUsageLine
    ) where

import Data.Version (Version)
import Singular.CLI.Declared
    ( blueprint
    , environmentLog
    , environmentPassphrase
    , environmentState
    , exitStatuses
    , keyShape
    , nodeShape
    , passphraseFd
    , preprodExample
    , receipt
    , registryNodeShape
    , registryShape
    , seed
    , signerParagraph
    , stateDir
    , tracingShape
    , writeShape
    )
import Singular.CLI.Options
    ( Flag (..)
    , Leaf (..)
    , Node (..)
    , Program (..)
    , Shape (..)
    , helpText
    , standing
    , switch'
    , usageText
    , valued
    )

-- | The program, at the version it was built as.
singularProgram :: Version -> Program
singularProgram version =
    Program
        { programName = "singular"
        , programSummary =
            "Create and read a Singular registry on Cardano, and sign and submit bundles."
        , programVersion = version
        , programNodes =
            [registryGroup, walletGroup, submitLeaf, bundleCheckLeaf]
        , programFooter =
            [ ""
            , "Every command takes --trace, --trace-to and --trace-format to narrate"
            , "what it does; standard output carries only the command's result."
            ]
        }

-- | The help page of a command (the overview for none).
singularHelp :: Version -> [(String, String)] -> [String] -> String
singularHelp version = helpText (singularProgram version)

-- | The usage line of a command.
singularUsageLine :: Version -> [String] -> [String]
singularUsageLine version = usageText (singularProgram version)

registryGroup :: Node
registryGroup =
    Group
        "registry"
        "Create a registry and read its keys"
        [ "Creation makes the registry of an application: its state, a single \
          \output that holds the registry's token and the root of its keys. The \
          \registry is named by its seed, an output of your wallet, and by the \
          \application whose policy the state validator is made for. Creation \
          \takes the compiled validators of the release (--blueprint) and a single \
          \signer. Inspect reads a registry address and a key without either."
        ]
        [stateCreateLeaf, inspectLeaf]

walletGroup :: Node
walletGroup =
    Group
        "wallet"
        "Keep a signing key in an encrypted vault"
        [ "The wallet commands are local: they take no provider, blueprint or \
          \registry setting, and refuse each by name. The passphrase is read from \
          \the terminal with the echo off, as one line from --passphrase-fd, or on a \
          \development network from the variable SINGULAR_PASSPHRASE; it is never \
          \an argument or a key of the config file, and no output, refusal or trace \
          \names it."
        ]
        [walletCreateLeaf, walletAddressLeaf, walletSignLeaf]

-- ---------------------------------------------------------------------------
-- state

stateCreateLeaf :: Node
stateCreateLeaf =
    Runs
        Leaf
            { leafName = "create"
            , leafSummary = "Create the registry of an application"
            , leafDescription =
                [ "A registry is created by an application: the state validator \
                  \refuses a creation that does not mint the application's \
                  \configuration token, and only the application's own program \
                  \adds that step. This program composes no application and \
                  \refuses to create a registry before it publishes or sends \
                  \anything; create it with the application's own command, which takes the \
                  \same arguments."
                , "Creates one registry of the application whose policy is given, by \
                  \spending a seed output of your wallet, and prints the registry's \
                  \address, its state token and the transactions it sent. The first \
                  \registry of an application publishes the state validator as a \
                  \reference script, in a transaction of its own, before it creates \
                  \the registry; a later registry finds the live copy and sends one \
                  \transaction."
                , "The seed fixes the registry's identity. The wallet funds the \
                  \transactions and keeps their change."
                , signerParagraph
                ]
            , leafShape =
                Each
                    [ Takes stateDir
                    , Needs blueprint
                    , Needs stateApplicationPolicy
                    , Takes seed
                    , nodeShape
                    , writeShape
                    , tracingShape
                    ]
            , leafWord = Nothing
            , leafEnvironment =
                [environmentLog, environmentState, environmentPassphrase]
            , leafExamples =
                [ "singular registry create --blueprint plutus.json \\"
                , "    --application-policy <policy> \\"
                , "    " <> preprodExample <> " \\"
                , "    --vault alice.vault"
                ]
            , leafNotes = exitStatuses
            }

-- ---------------------------------------------------------------------------
-- wallet and submit

walletCreateLeaf :: Node
walletCreateLeaf =
    Runs
        Leaf
            { leafName = "create"
            , leafSummary = "Create a vault with a fresh key"
            , leafDescription =
                [ "Draws a fresh payment signing key from the operating system's \
                  \entropy, seals it into a new vault file under the passphrase, \
                  \and prints the key's enterprise address for the network. It \
                  \refuses a path that exists and leaves its bytes untouched; a \
                  \failed write removes what it made. The passphrase is asked twice at the terminal, or read from \
                  \--passphrase-fd or, on a development network, from \
                  \SINGULAR_PASSPHRASE."
                ]
            , leafShape =
                Each
                    [ Needs vaultToCreate
                    , Needs networkMagicOfAddress
                    , Takes passphraseFd
                    , tracingShape
                    ]
            , leafWord = Nothing
            , leafEnvironment = [environmentLog, environmentPassphrase]
            , leafExamples =
                ["singular wallet create --vault alice.vault --network-magic 1"]
            , leafNotes =
                [ "Prints the address on one line of standard output."
                , "Exit status 0 on success, 1 when the vault could not be made, 2 for a command line it refused."
                ]
            }

walletAddressLeaf :: Node
walletAddressLeaf =
    Runs
        Leaf
            { leafName = "address"
            , leafSummary = "Print the address of a vault's key"
            , leafDescription =
                [ "Opens the vault and prints the same address wallet create \
                  \printed for the same network. The passphrase is asked once at the terminal, or read from \
                  \--passphrase-fd or, on a development network, from \
                  \SINGULAR_PASSPHRASE."
                ]
            , leafShape =
                Each
                    [ Needs vaultToOpen
                    , Needs networkMagicOfAddress
                    , Takes passphraseFd
                    , tracingShape
                    ]
            , leafWord = Nothing
            , leafEnvironment = [environmentLog, environmentPassphrase]
            , leafExamples =
                ["singular wallet address --vault alice.vault --network-magic 1"]
            , leafNotes =
                [ "Prints the address on one line of standard output."
                , "Exit status 0 on success, 1 when the vault could not be opened, 2 for a command line it refused."
                ]
            }

walletSignLeaf :: Node
walletSignLeaf =
    Runs
        Leaf
            { leafName = "sign"
            , leafSummary = "Sign a bundle of transactions offline"
            , leafDescription =
                [ "Witnesses a bundle of unsigned transactions from the vault, \
                  \offline: one witness file per transaction, named by the \
                  \transaction's identity and created exclusively. The network \
                  \comes from the bundle. A bundle whose identities, deadlines or \
                  \signers disagree with its transactions, or whose signers do not \
                  \include this vault's address, is refused by name and nothing is \
                  \written. No provider setting is read."
                ]
            , leafShape =
                Each
                    [ Needs vaultToOpen
                    , Takes passphraseFd
                    , Takes witnessDirectory
                    , tracingShape
                    ]
            , leafWord =
                Just
                    ( "BUNDLE"
                    , "The bundle of unsigned transactions a write with --bundle wrote."
                    )
            , leafEnvironment = [environmentLog, environmentPassphrase]
            , leafExamples =
                [ "singular wallet sign bundle.json --vault alice.vault --out witnesses"
                ]
            , leafNotes =
                [ "Writes one .witness file per transaction; prints nothing on standard output."
                , "Exit status 0 on success, 1 when the bundle was refused, 2 for a command line it refused."
                ]
            }

submitLeaf :: Node
submitLeaf =
    Runs
        Leaf
            { leafName = "submit"
            , leafSummary = "Send a signed bundle, print its receipt"
            , leafDescription =
                [ "Sends a bundle its signers witnessed. Each witness file, or each \
                  \.witness file of a directory, is matched to a transaction by its \
                  \signature, and every check runs before the first send: a witness \
                  \for no transaction or for a key no transaction needs, a missing \
                  \witness, an input found nowhere and a body the tip has expired \
                  \(rebuild the bundle) are refused by name."
                , "The transactions the chain does not hold are sent in the bundle's \
                  \order, each confirmed before the next; an uncertain answer stops \
                  \the run as partial and nothing is sent again, so running it again \
                  \sends only the rest. It takes no wallet key and no vault, and \
                  \keeps no state."
                ]
            , leafShape =
                Each
                    [ Needs witnesses
                    , nodeShape
                    , Takes receipt
                    , tracingShape
                    ]
            , leafWord = Just ("BUNDLE", "The bundle of unsigned transactions.")
            , leafEnvironment = [environmentLog]
            , leafExamples =
                [ "singular submit bundle.json --witnesses witnesses \\"
                , "    " <> preprodExample
                ]
            , leafNotes =
                "The receipt is read back from the chain and printed as JSON on standard output."
                    : drop 1 exitStatuses
            }

bundleCheckLeaf :: Node
bundleCheckLeaf =
    Runs
        Leaf
            { leafName = "bundle-check"
            , leafSummary =
                "Check an unsigned bundle against the chain, print its report"
            , leafDescription =
                [ "Reads the unsigned bundle a command staged for an external signer, against the chain, before it is signed. Every transaction is checked in the bundle's order, with what the earlier transactions of the bundle create laid over the chain: its inputs, reference inputs and collateral are live outputs, the fee covers the minimum for the signed size, the integrity hash, the execution budgets, the collateral, the balance, the payer and the validity bound are what the protocol parameters and the tip require. A check that cannot be computed because an input is not resolved fails; none is skipped."
                , "One JSON report names what was read, the numbers behind every check and each verdict. The command takes no wallet key and no vault, and sends nothing."
                ]
            , leafShape =
                Each
                    [ nodeShape
                    , Takes receipt
                    , tracingShape
                    ]
            , leafWord = Just ("BUNDLE", "The bundle of unsigned transactions.")
            , leafEnvironment = [environmentLog]
            , leafExamples =
                [ "singular bundle-check bundle.json \\"
                , "    " <> preprodExample
                ]
            , leafNotes =
                [ "The report is printed as JSON on standard output; --receipt also writes it to FILE."
                , "Exit status 0 when every check of every transaction passes, 1 when one fails, 2 for a command line it refused, a bundle it cannot read or decode, or a chain it cannot read."
                ]
            }

-- ---------------------------------------------------------------------------
-- flags only this program reads, or reads with its own words

stateApplicationPolicy :: Flag
stateApplicationPolicy =
    valued
        "--application-policy"
        "HEX"
        "The policy of the application the registry is for: 56 hex characters, a 28-byte hash. It is the one parameter of the state validator."

vaultToCreate :: Flag
vaultToCreate =
    standing
        ( valued
            "--vault"
            "FILE"
            "The new vault file to create; an existing path is refused."
        )

vaultToOpen :: Flag
vaultToOpen = standing (valued "--vault" "FILE" "The vault to open.")

networkMagicOfAddress :: Flag
networkMagicOfAddress =
    valued "--network-magic" "N" "The network the address is built for."

witnessDirectory :: Flag
witnessDirectory =
    (valued "--out" "DIR" "Directory the witness files are written to.")
        { flagDefault = Just "the bundle's directory"
        }

witnesses :: Flag
witnesses =
    valued
        "--witnesses"
        "FILE"
        "A witness file from wallet sign, or a directory of them; give it once for each."

inspectLeaf :: Node
inspectLeaf =
    Runs
        Leaf
            { leafName = "inspect"
            , leafSummary = "Read a key and identify its application"
            , leafDescription =
                [ "Reads the registry address and a key without a signer or blueprint. Reports active, terminal, never registered, unavailable, or a refusal with its reason. An active answer prints the holding's datum as data, without interpreting it. The release table identifies the application's policy, script and releases."
                , "Active custody needs one asset lookup. With no active token the reader authenticates the state and replays its public history to read the key's leaf. An empty or failed provider answer never proves absence."
                ]
            , leafShape =
                Each
                    [ registryShape
                    , keyShape
                    , registryNodeShape
                    , Takes
                        (switch' "--json" "Print the answer as JSON instead of human text.")
                    , Takes
                        ( switch'
                            "--query-work"
                            "Report provider calls, rows and bytes per read and in total."
                        )
                    , tracingShape
                    ]
            , leafWord = Nothing
            , leafEnvironment = [environmentLog]
            , leafExamples =
                [ "singular registry inspect --registry <address> --key my-key --koios-url https://preprod.koios.rest/api/v1"
                ]
            , leafNotes =
                [ "Human text by default; --json prints one object. Exit 0: an answer (active, terminal or never registered). Exit 1: unavailable read. Exit 2: refused evidence or invalid command line. See docs/singular-node.md#reading-a-key."
                ]
            }

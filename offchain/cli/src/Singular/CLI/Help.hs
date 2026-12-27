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

import Cardano.Wallet.Tools.Wallet (walletSummary)
import Data.Version (Version)
import Singular.CLI.Declared
    ( blueprint
    , confirmTimeout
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
    , signingKeyVault
    , stateDir
    , tracingShape
    , vaultIdentity
    , writeShape
    )
import Singular.CLI.Options
    ( Flag (..)
    , Leaf (..)
    , Node (..)
    , Program (..)
    , Shape (..)
    , helpText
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
            "Create and read a Singular registry on Cardano, and keep keys and send bundles with the wallet commands."
        , programVersion = version
        , programNodes =
            [registryGroup, walletLeaf, bundleCheckLeaf]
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
        "Create a registry, read its keys, go on with a saved run"
        [ "Creation makes the registry of an application: its state, a single \
          \output that holds the registry's token and the root of its keys. The \
          \registry is named by its seed, an output of your wallet, and by the \
          \application whose policy the state validator is made for. Creation \
          \takes the compiled validators of the release (--blueprint) and a single \
          \signer. Inspect reads a registry address and a key without either."
        , "Continue sends what is left of a run that was saved and stopped."
        ]
        [stateCreateLeaf, continueLeaf, inspectLeaf]

continueLeaf :: Node
continueLeaf =
    Runs
        Leaf
            { leafName = "continue"
            , leafSummary = "Send what is left of a saved run that stopped"
            , leafDescription =
                [ "A run signed from a vault builds every transaction and saves them together, unsigned, before it sends the first one. When it stops part way, this command sends what the chain still lacks of that saved run, and nothing else: nothing is built anew, and the result fields and files of the first command are not made again."
                , "Before the first signature it prints the list it will send, with the fees and the time the first of them expires. It looks at the chain again before each send, and once more before it says it succeeded. A transaction counts as done only when the chain shows it with successful scripts. When the time of one still to be sent is over, it only reports what landed and what did not."
                , "It takes the whole hash of the bundle, as the stopped run named it, and the signing vault of that run."
                ]
            , leafShape =
                Each
                    [ Takes stateDir
                    , nodeShape
                    , Needs signingKeyVault
                    , Takes vaultIdentity
                    , Takes passphraseFd
                    , Takes confirmTimeout
                    , Takes receipt
                    , tracingShape
                    ]
            , leafWord =
                Just ("BUNDLE_HASH", "The whole hash of the saved bundle.")
            , leafEnvironment =
                [environmentLog, environmentState, environmentPassphrase]
            , leafExamples =
                [ "singular registry continue <bundle hash> \\"
                , "    " <> preprodExample <> " \\"
                , "    --signing-key-vault alice.vault"
                ]
            , leafNotes = exitStatuses
            }

walletLeaf :: Node
walletLeaf =
    Runs
        Leaf
            { leafName = "wallet"
            , leafSummary = walletSummary
            , leafDescription =
                [ "The wallet commands of cardano-wallet-tools, mounted unchanged: seal, sign-tx, bundle check, create, address, sign, submit and send, with their own flags, variables, configuration file, help pages and exit statuses. Submitting a signed bundle is singular wallet submit."
                , "Run singular wallet --help for the commands, and singular wallet COMMAND --help for one."
                ]
            , leafShape = Each []
            , leafWord = Nothing
            , leafEnvironment = []
            , leafExamples =
                ["singular wallet submit bundle.json --witnesses witnesses"]
            , leafNotes =
                [ "Output and exit statuses are the wallet library's: each command's help page lists them."
                ]
            }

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
                , "    --signing-key-vault alice.vault"
                ]
            , leafNotes = exitStatuses
            }

-- ---------------------------------------------------------------------------
-- wallet and submit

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
                            "Report provider calls and answered rows per read and in total."
                        )
                    , tracingShape
                    ]
            , leafWord = Nothing
            , leafEnvironment = [environmentLog]
            , leafExamples =
                [ "singular registry inspect --registry <address> --key my-key --koios-url https://preprod.koios.rest/api/v1 --network-magic 1"
                ]
            , leafNotes =
                [ "Human text by default; --json prints one object. Exit 0: an answer (active, terminal or never registered). Exit 1: unavailable read. Exit 2: refused evidence or invalid command line. See docs/singular-node.md#reading-a-key."
                ]
            }

{- | Capabilities retained by a command or runner. Reads use the explicit
network and generic provider; submission accepts only signed bytes; clocks
and bounded confirmation belong to the caller's effect composition.

IO confirmation runs on the command's calling thread. Its implementation
must be interruptible, including transport waits and resource cleanup, and
must propagate asynchronous exceptions rather than convert them into a
provider verdict. Blocking uninterruptibly delays both deadlines and caller
cancellation until that block is released; there is no detached worker to
continue confirmation after the command.
-}
module Singular.Registry.Capabilities
    ( Capabilities (..)
    , sessionReceipt
    , sessionReceipts
    ) where

import Cardano.Tx.Ledger (ConwayTx)
import Data.Aeson (Value (..), object, toJSON, (.=))
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Base16 qualified as B16
import Data.Function (on)
import Data.List (nubBy)
import Data.Text (Text)
import Data.Text.Encoding (decodeUtf8)
import Singular.Registry.Evidence
    ( SessionBinding (..)
    , SessionId (..)
    )
import Singular.Registry.LedgerProvider
    ( LedgerProvider
    , Network (..)
    , Session (..)
    , SubmitResult
    )
import Singular.Registry.SessionEvidence (FactRecord (..))
import Singular.Registry.Signing (SignedTx)

data Capabilities w m = Capabilities
    { capReads :: (Network, LedgerProvider w m)
    {- ^ The provider, undecorated: each scope that reads wraps it with its own
    tracer ('Singular.Registry.ProviderTrace.tracedLedgerProvider')
    -}
    , capSubmit :: SignedTx -> m SubmitResult
    , capConfirm :: ConwayTx -> m ()
    {- ^ Confirm exactly this signed transaction without resubmitting it.
    For IO callers this action and its cleanup must be interruptible: a
    command runs it on its calling thread under its confirmation deadline.
    Provider failures, wait failures and caller cancellation retain their
    distinct identities. An uninterruptible replacement delays command
    return until it releases; it does not gain a background worker.
    -}
    , capFacts :: m [FactRecord]
    , capTrace :: m [Value]
    }

{- | Only the actual scope's facts and source exchanges; later confirmation
and prior funding scopes cannot enter this body's evidence.
-}
sessionReceipt
    :: (Monad m) => Capabilities w m -> Session w n -> m Value
sessionReceipt capabilities session = do
    facts <- capFacts capabilities
    trace <- capTrace capabilities
    pure $
        receiptOf
            (sessionId session)
            (sessionNetwork session)
            (sessionBinding session)
            facts
            trace

{- | The receipt of every session whose reads these capabilities recorded, in
the order of its first fact, each as 'sessionReceipt' states it. A command
that recorded no fact has no session evidence, and says so with 'Null': a
session without a fact is not presented as observed coverage.
-}
sessionReceipts :: (Monad m) => Capabilities w m -> m Value
sessionReceipts capabilities = do
    facts <- capFacts capabilities
    trace <- capTrace capabilities
    pure $ case nubBy ((==) `on` factSession) facts of
        [] -> Null
        firsts ->
            toJSON
                [ receiptOf
                    (factSession first)
                    (factNetwork first)
                    (factBinding first)
                    facts
                    trace
                | first <- firsts
                ]

{- | One session's receipt: its identity, network and binding, the facts of that
session as recorded with their verdicts, and the raw source records of that
session. The one representation of the signing path's journal and of the
command receipts.
-}
receiptOf
    :: SessionId
    -> Network
    -> SessionBinding
    -> [FactRecord]
    -> [Value]
    -> Value
receiptOf identity@(SessionId label) (Network magic) sessionBinding' facts trace =
    object
        [ "session" .= label
        , "networkMagic" .= magic
        , "binding" .= binding
        , "facts" .= toJSON (filter ((== identity) . factSession) facts)
        , "rawSources" .= filter sameScope trace
        ]
  where
    sameScope (Object fields) = KeyMap.lookup "session" fields == Just (String label)
    sameScope _ = False
    binding = case sessionBinding' of
        Unbound -> object ["kind" .= ("Unbound" :: Text)]
        Bound slot header ->
            object
                [ "kind" .= ("Bound" :: Text)
                , "slot" .= slot
                , "headerHash" .= decodeUtf8 (B16.encode header)
                ]

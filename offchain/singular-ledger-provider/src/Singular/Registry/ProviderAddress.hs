{- |
Module      : Singular.Registry.ProviderAddress
Description : The provider's address, shown without its secret parts
License     : Apache-2.0

An address of a ledger provider as a person gave it. It may carry a user, a
password, a query or a fragment, and any of them may be a secret, so showing
an address gives its scheme, host, port and path only. The text as given
leaves through 'addressAsGiven', for the two places that have to hand it to
the wallet library and the provider's library.
-}
module Singular.Registry.ProviderAddress
    ( ProviderAddress
    , providerAddress
    , addressAsGiven
    , shownAddress
    , wholeAddress
    , shownAddressValue
    , shownWord
    , shownPath
    , notAnAddress
    ) where

import Control.Monad (guard)
import Data.Char (toLower)
import Data.List (isInfixOf)
import Network.URI
    ( URI (..)
    , URIAuth (..)
    , escapeURIString
    , isAllowedInURI
    , parseURI
    )
import Text.Read (readMaybe)

{- | A provider's address: the text as given, then the text to show. 'show'
gives 'shownAddress', never the text given. Neither is a record field, so no
module that imports the type can change one of them.
-}
data ProviderAddress = ProviderAddress String String
    deriving stock (Eq)

instance Show ProviderAddress where
    showsPrec d = showsPrec d . shownAddress

{- | The address exactly as given, secrets included: only what hands the
address to the wallet library or to the provider's library reads it.
-}
addressAsGiven :: ProviderAddress -> String
addressAsGiven (ProviderAddress given _) = given

-- | The address as given without user, password, query and fragment.
shownAddress :: ProviderAddress -> String
shownAddress (ProviderAddress _ shown) = shown

{- | The address when showing it leaves nothing out: 'Nothing' for one that
holds a part that is not shown, which cannot be typed again from what is
shown.
-}
wholeAddress :: ProviderAddress -> Maybe String
wholeAddress (ProviderAddress given shown) =
    shown <$ guard (given == shown)

{- | Read an http or https address. 'Nothing' for a text the provider's HTTP
client would not take, and for one with an @\@@ left after its host: a
password holding @\/@, @?@ or @#@ ends the host early, and would otherwise
be read as part of the path.
-}
providerAddress :: String -> Maybe ProviderAddress
providerAddress given = do
    uri <- parseURI (escapeURIString isAllowedInURI given)
    scheme <- case break (== ':') given of
        (scheme, ':' : '/' : '/' : _)
            | map toLower scheme `elem` ["http", "https"] -> Just scheme
        _ -> Nothing
    URIAuth{uriPort} <- uriAuthority uri
    case uriPort of
        ':' : port
            | not (null port)
            , maybe True (< 0) (readMaybe port :: Maybe Int) ->
                Nothing
        _ -> Just ()
    let (authority, rest) =
            break (`elem` hostEnds) (drop (length scheme + 3) given)
        hostEnds = "/?#" :: String
        host = reverse (takeWhile (/= '@') (reverse authority))
        queryStarts = "?#" :: String
    if '@' `elem` rest
        then Nothing
        else
            Just $
                ProviderAddress given $
                    scheme
                        <> "://"
                        <> host
                        <> takeWhile (`notElem` queryStarts) rest

{- | The value of the address setting as it may be repeated: an address
without its secret parts, and anything else not at all.
-}
shownAddressValue :: String -> String
shownAddressValue =
    maybe "(an address, not shown)" shownAddress . providerAddress

{- | A word of a command line as a refusal may repeat it. A word that holds
@http:@ or @https:@ in any letter case, @:\/\/@ or an @\@@ is taken for an
address: it is repeated without its secret parts, or not at all when they
cannot be told apart. Any other word is repeated as it is.
-}
shownWord :: String -> String
shownWord word
    | any (`isInfixOf` map toLower word) ["http:", "https:", "://", "@"] =
        shownAddressValue word
    | otherwise = word

{- | A value given as the path of a file, as a refusal may repeat it:
'shownWord' with one exception. A value whose only sign of an address is an
@\@@ with no @:@ before it is a path, as of a folder named after an account,
and is repeated as it is.
-}
shownPath :: String -> String
shownPath value
    | onlyAnAt = value
    | otherwise = shownWord value
  where
    onlyAnAt =
        not (any (`isInfixOf` map toLower value) ["http:", "https:", "://"])
            && ':' `notElem` beforeTheLastAt
    beforeTheLastAt = reverse (drop 1 (dropWhile (/= '@') (reverse value)))

-- | What a refusal says of a setting whose value 'providerAddress' does not read.
notAnAddress :: String
notAnAddress = "is not an http or https address"

{- |
Module      : Main
Description : One JSON document in, one JSON document out
License     : Apache-2.0

The first line of the input is the document, the last line of the output the
answer. In between the program may write lines with one HTTP request each, and
reads the raw HTTP answer to each from the next line of the input. When the
input ends instead, the request stays unanswered.
-}
module Main (main) where

import Data.Aeson (decodeStrict, encode, object, (.=))
import Data.ByteString.Char8 qualified as BS
import Data.ByteString.Lazy.Char8 qualified as BL
import Singular.BrowserProof (answer)
import System.IO (hFlush, isEOF, stdout)

main :: IO ()
main = BS.getLine >>= answer ask . BL.fromStrict >>= BL.putStrLn
  where
    ask request = do
        BL.putStrLn (encode (object ["request" .= request]))
        hFlush stdout
        ended <- isEOF
        if ended then pure Nothing else decodeStrict <$> BS.getLine

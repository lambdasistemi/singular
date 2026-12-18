{-# LANGUAGE DataKinds #-}
{-# LANGUAGE GADTs #-}

{- |
Module      : Singular.Provider.Lockness.Stand
Description : Where a state read stands
License     : Apache-2.0

haskell-lockness types a read's place by the provider's profile: the tip for
any provider, a named point only for one that reads at named points.
-}
module Singular.Provider.Lockness.Stand
    ( standing
    ) where

import Lockness.Seam.Capability (SProfile (..))
import Lockness.Seam.Objects qualified as O
import Lockness.Seam.Reader (At, atPoint, atTip)

{- | The place a read stands, for a provider of the profile: none when the
read names a point and the provider holds no named point.
-}
standing :: SProfile p -> O.ReadAt -> Maybe (At p)
standing profile = \case
    O.AtTip -> Just atTip
    O.AtPoint point -> case profile of
        SBound _ -> Just (atPoint point)
        SUnbound -> Nothing

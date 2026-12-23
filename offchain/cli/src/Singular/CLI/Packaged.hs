{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.CLI.Packaged
Description : An application executable, declared as one value for the packaged front door
License     : Apache-2.0

An application executable is one call to the packaged front door with one
'Packaged' value: the program's identity, the registry application, what the
application adds to a registry's creation and fold (the host), and the
application's own commands, each declared once with its flags. @singular@ is
the front door with 'neutralPackaged'.

The application's commands join Singular's program declaration, and the flags
they declare join the flags the binary reads. A command line naming one of
Singular's commands is read as Singular reads it; a line naming an
application command is read by that command's own reading, over the flags of
its declaration and no others. Everything before the commands (the sources of
settings, the tracing flags, the refusals and their hints) is Singular's.
-}
module Singular.CLI.Packaged
    ( Packaged (..)
    , AppGroup (..)
    , AppCommand (..)
    , AppRun
    , neutralPackaged
    , composePackaged
    , Invocation (..)
    , readPackaged
    , runInvocation
    ) where

import Control.Monad (unless)
import Data.List (nub, sortOn, (\\))
import Data.Maybe (isNothing)
import Data.Version (Version)
import System.Exit (ExitCode)

import Singular.CLI (runHosted)
import Singular.CLI.Command
    ( CLIError (..)
    , Command (..)
    , InvocationBinary (..)
    , commandOver
    , readInvocationFrom
    , singularBinary
    , singularVersion
    )
import Singular.CLI.Help (singularProgram)
import Singular.CLI.Options
    ( Flag (..)
    , Leaf (..)
    , Node (..)
    , Program (..)
    , Raw (..)
    , commandPaths
    , lintDeclaration
    , resolvePath
    , shapeFlags
    )
import Singular.CLI.Session (Env)
import Singular.CLI.Sources (Sources (sourceEnvironment))
import Singular.CLI.State (Host, neutralHost)
import Singular.CLI.Trace (TraceRequest)
import Singular.Registry.Application (Application, neutralApplication)
import Singular.Registry.ProviderAddress (shownWord)

-- | What one application command does, over the provider environment the front door composed.
type AppRun = Env -> IO ExitCode

-- | A group of commands the application introduces: where it stands, one line, and what it is for.
data AppGroup = AppGroup
    { groupPath :: [String]
    -- ^ the group words above it, then its own name
    , groupSummary :: String
    -- ^ one line, as listed beside its siblings
    , groupDescription :: [String]
    -- ^ what it is for, one paragraph each
    }

-- | One command of an application, declared once.
data AppCommand = AppCommand
    { appGroup :: [String]
    {- ^ the group words above the command: one of Singular's groups, or a
    group the application declares
    -}
    , appLeaf :: Leaf
    {- ^ the command's declaration: its name is the last word of its path and
    its settings shape is the only list of the flags it accepts
    -}
    , appReading
        :: [(String, String)]
        -> Maybe String
        -> [(String, Maybe String)]
        -> Either CLIError AppRun
    {- ^ from the environment, the positional word and the flags, filled from
    the environment and the configuration file with the tracing flags taken
    out, to a refusal or a run; no file, terminal or provider is touched
    -}
    }

-- | The application executable, as the packaged front door takes it.
data Packaged = Packaged
    { packagedName :: String
    -- ^ the program's name: it starts every refusal and names the program in every help page
    , packagedSummary :: String
    -- ^ one line saying what the program is for
    , packagedVersion :: Version
    -- ^ the version the version line shows
    , packagedFooter :: [String]
    -- ^ the lines that close the overview
    , packagedApplication :: Application
    -- ^ the registry application: its name, executable, pin, decoder and holding rules
    , packagedHost :: Host
    {- ^ what the application adds to a registry's creation and fold; the
    fold contribution is the fold's application
    -}
    , packagedGroups :: [AppGroup]
    -- ^ the groups of commands the application introduces
    , packagedCommands :: [AppCommand]
    -- ^ the application's commands, in the order the overview lists them
    }

-- | Singular's own program: the neutral registry application and host, and no command of its own.
neutralPackaged :: Packaged
neutralPackaged =
    Packaged
        { packagedName = programName base
        , packagedSummary = programSummary base
        , packagedVersion = singularVersion
        , packagedFooter = programFooter base
        , packagedApplication = neutralApplication
        , packagedHost = neutralHost
        , packagedGroups = []
        , packagedCommands = []
        }
  where
    base = singularProgram singularVersion

-- | The path of a command: its group words, then its name.
appPath :: AppCommand -> [String]
appPath command = appGroup command <> [leafName (appLeaf command)]

-- | The program the front door declares: Singular's commands, then the application's.
packagedProgram :: Packaged -> Program
packagedProgram packaged =
    Program
        { programName = packagedName packaged
        , programSummary = packagedSummary packaged
        , programVersion = packagedVersion packaged
        , -- a group stands inside its parent whatever order they were declared in
          programNodes =
            foldl
                ( \nodes command -> insertAt (appGroup command) (Runs (appLeaf command)) nodes
                )
                ( foldl
                    ( \nodes (AppGroup path summary description) ->
                        insertAt (init path) (Group (last path) summary description []) nodes
                    )
                    (programNodes (singularProgram singularVersion))
                    (sortOn (length . groupPath) (packagedGroups packaged))
                )
                (packagedCommands packaged)
        , programFooter = packagedFooter packaged
        }

-- | A node put last among the nodes of the group a path names.
insertAt :: [String] -> Node -> [Node] -> [Node]
insertAt path node nodes = case path of
    [] -> nodes <> [node]
    word : rest -> map (below word rest) nodes
  where
    below word rest = \case
        Group name summary description kids
            | name == word ->
                Group name summary description (insertAt rest node kids)
        other -> other

{- | The binary description the reader reads: the program composed from
Singular's and the application's declarations, the flags of the application's
commands read beside Singular's, and Singular's retired variables. A
composition that cannot stand is refused with the sentence saying why: a path
Singular already runs, two commands at one path, a command in a group nobody
declares, a flag read as a switch by one and a value by the other, or a
declaration the help library cannot draw.
-}
composePackaged :: Packaged -> Either String InvocationBinary
composePackaged packaged = do
    checkGroupsOnce declared
    mapM_ checkGroup (packagedGroups packaged)
    mapM_ checkCommand (packagedCommands packaged)
    checkOnce (map appPath (packagedCommands packaged))
    mapM_ checkFlagKind (applicationFlags packaged)
    unless (lintDeclaration program) $
        Left
            "the commands declared do not form a declaration the help library can draw"
    Right
        singularBinary
            { binaryProgram = program
            , binaryValued = binaryValued singularBinary <> map flagName valuedNew
            , binarySwitches =
                binarySwitches singularBinary <> map flagName switchesNew
            }
  where
    program = packagedProgram packaged
    singular = singularProgram singularVersion
    singularPaths = commandPaths singular
    singularGroups = groupPathsOf singular
    commandPathsDeclared = map appPath (packagedCommands packaged)
    declared = [groupPath g | g <- packagedGroups packaged]
    quoted path = "`" <> unwords path <> "`"
    checkGroup (AppGroup path _ _)
        | null path = Left "a group is declared with no name"
        | path `elem` singularPaths =
            Left
                ( "the group "
                    <> quoted path
                    <> " is Singular's own: declare the commands in it, not the group"
                )
        | path `elem` commandPathsDeclared =
            Left
                ( "the group "
                    <> quoted path
                    <> " is also the path of a command the application declares"
                )
        | not (all isWord path) =
            Left ("the group " <> quoted path <> " is not named by words")
        | init path `notElem` [] : singularGroups <> declared =
            Left
                ( "the group "
                    <> quoted path
                    <> " stands in "
                    <> quoted (init path)
                    <> ", which nobody declares"
                )
        | otherwise = Right ()
    checkCommand command
        | path `elem` singularPaths =
            Left
                ("the command " <> quoted path <> " is a path Singular already runs")
        | path `elem` declared =
            Left
                ( "the command "
                    <> quoted path
                    <> " is a path of a group the application declares"
                )
        | not (all isWord path) =
            Left ("the command " <> quoted path <> " is not named by words")
        | appGroup command `notElem` [] : singularGroups <> declared =
            Left
                ( "the command "
                    <> quoted path
                    <> " stands in the group "
                    <> quoted (appGroup command)
                    <> ", which nobody declares"
                )
        | otherwise = Right ()
      where
        path = appPath command
    checkGroupsOnce paths = case paths \\ nub paths of
        path : _ -> Left ("two groups are declared at " <> quoted path)
        [] -> Right ()
    isWord word = not (null word) && ' ' `notElem` word && take 1 word /= "-"
    checkOnce paths = case paths \\ nub paths of
        path : _ -> Left ("two commands are declared at " <> quoted path)
        [] -> Right ()
    checkFlagKind flag
        | flagName flag `elem` binaryValued singularBinary && isSwitch flag =
            Left
                ( flagName flag
                    <> " is declared as a switch, and Singular reads it with a value"
                )
        | flagName flag `elem` binarySwitches singularBinary
            && not (isSwitch flag) =
            Left
                ( flagName flag
                    <> " is declared with a value, and Singular reads it as a switch"
                )
        | otherwise = Right ()
    isSwitch = isNothing . flagMetavar
    new =
        [ flag
        | flag <- applicationFlags packaged
        , flagName flag
            `notElem` binaryValued singularBinary <> binarySwitches singularBinary
        ]
    valuedNew = nub' [flag | flag <- new, not (isSwitch flag)]
    switchesNew = nub' [flag | flag <- new, isSwitch flag]
    nub' flags =
        [ f
        | (i, f) <- zip [0 :: Int ..] flags
        , flagName f `notElem` map flagName (take i flags)
        ]

-- | Every flag any application command's settings shape names.
applicationFlags :: Packaged -> [Flag]
applicationFlags packaged =
    concatMap
        (shapeFlags . leafShape . appLeaf)
        (packagedCommands packaged)

-- | What a command line asks for: one of Singular's commands, or one of the application's.
data Invocation
    = Registered Command
    | Applied AppRun

{- | A whole command line of the packaged binary, in the order Singular's own
binary reads it: the line is read over every flag the binary accepts, the
sources fill what it leaves out, the tracing flags are taken out and judged,
then the command is read. A request for help or the version is answered from
the composed declarations. A Singular command is refused a flag only an
application command declares. An application command is refused every flag
its own declaration does not have, by name, before its reading runs.
-}
readPackaged
    :: Packaged
    -> InvocationBinary
    -> Sources
    -> [String]
    -> Either CLIError (Invocation, TraceRequest)
readPackaged packaged binary sources =
    readInvocationFrom
        binary
        (decide (sourceEnvironment sources))
        isHelp
        sources
  where
    isHelp = \case
        Registered (Help _) -> True
        _ -> False
    program = binaryProgram binary
    singularLeaves = leafPaths (singularProgram singularVersion)
    applicationOnly =
        [ flagName flag
        | flag <- applicationFlags packaged
        , flagName flag
            `notElem` binaryValued singularBinary <> binarySwitches singularBinary
        ]
    decide environment raw@(Raw ws flags) =
        let (path, rest) = resolvePath program ws
            asked = any ((`elem` ["--help", "--version"]) . fst) flags
        in  case [ command
                 | command <- packagedCommands packaged
                 , appPath command == path
                 ] of
                command : _
                    | not asked -> applied environment command path rest flags
                _
                    | not asked
                    , path `elem` singularLeaves
                    , flag : _ <- [name | (name, _) <- flags, name `elem` applicationOnly] ->
                        Left (BadValue flag ("is not accepted by " <> unwords path))
                    | otherwise -> Registered <$> commandOver program environment raw
    applied environment command path rest flags = do
        let leaf = appLeaf command
            accepted = map flagName (shapeFlags (leafShape leaf))
        word <- case (leafWord leaf, rest) of
            (Nothing, []) -> Right Nothing
            (Just _, [w]) -> Right (Just w)
            (Just (meta, _), []) -> Left (MissingFlag meta)
            _ -> Left (UnknownCommand (map shownWord (path <> rest)))
        let own = [flag | flag@(name, _) <- flags, name /= "--config"]
        mapM_
            ( \(name, _) ->
                unless (name `elem` accepted) $
                    Left (BadValue name ("is not accepted by " <> unwords path))
            )
            own
        Applied <$> appReading command environment word own

-- | The paths of the commands a program runs.
leafPaths :: Program -> [[String]]
leafPaths program = concatMap (below []) (programNodes program)
  where
    below prefix = \case
        Runs leaf -> [prefix <> [leafName leaf]]
        Group name _ _ kids -> concatMap (below (prefix <> [name])) kids

-- | Run what a command line asked for in the environment the front door composed.
runInvocation :: Packaged -> Env -> Invocation -> IO ExitCode
runInvocation packaged env = \case
    Registered command ->
        runHosted (packagedHost packaged) (packagedName packaged) env command
    Applied run -> run env

-- | The paths of the groups a program declares, not of its commands: a command has nothing inside it.
groupPathsOf :: Program -> [[String]]
groupPathsOf program = concatMap (below []) (programNodes program)
  where
    below prefix = \case
        Runs _ -> []
        Group name _ _ kids ->
            (prefix <> [name]) : concatMap (below (prefix <> [name])) kids

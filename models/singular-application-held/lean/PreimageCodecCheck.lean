import SingularApplicationHeld.Core
import Lean.Data.Json

/-! The byte codec of the preimages the model names by number, checked against the shared table of byte vectors
(`offchain/test/fixtures/preimage-vectors.json`). The model's `Codec` is abstract; this file gives it the Plutus
Data serialisation for the three roles whose fields the model holds as fixed-width identities (the state, the locator and
the configuration), and compares the bytes with the vectors of those roles whose policy is 28 bytes, name and
transaction 32 bytes. The roles with byte-string keys are outside the model's `Key := Nat` and stay checked by the
other layers. Run with `lake env lean --run PreimageCodecCheck.lean <table>`; the exit code is nonzero on a mismatch. -/

namespace PreimageCodecCheck
open Lean Singular SingularApplicationHeld

/-- Big-endian bytes of a number in a fixed width. -/
def beBytes (n width : Nat) : List Nat :=
  ((List.range width).reverse).map fun i => (n / 256 ^ i) % 256

/-- A CBOR head: the major type and its argument. -/
def head (major n : Nat) : List Nat :=
  if n < 24 then [major * 32 + n]
  else if n < 256 then [major * 32 + 24, n]
  else if n < 65536 then [major * 32 + 25] ++ beBytes n 2
  else if n < 4294967296 then [major * 32 + 26] ++ beBytes n 4
  else [major * 32 + 27] ++ beBytes n 8

/-- A byte string of at most 64 bytes. -/
def bstr (bytes : List Nat) : List Nat := head 2 bytes.length ++ bytes

def uint (n : Nat) : List Nat := head 0 n

/-- A Plutus Data list: the empty list is definite, any other is indefinite. -/
def lst (items : List (List Nat)) : List Nat :=
  if items.isEmpty then [0x80] else [0x9f] ++ items.flatten ++ [0xff]

/-- A constructor: the tag 121 plus its number, and its fields. -/
def constr (index : Nat) (fields : List (List Nat)) : List Nat := head 6 (121 + index) ++ lst fields

def outRef (r : OutRef) : List Nat := constr 0 [bstr (beBytes r.tx 32), uint r.index]
def registry (t : TokenId) : List Nat := constr 0 [bstr (beBytes t.policy 28), bstr (beBytes t.name 32)]

/-- The model's codec for the roles with fixed-width fields, numbered as `Preimage`. -/
def codec : Preimage → Option (List Nat)
  | .state seed application => some (constr 0 [outRef seed, bstr (beBytes application 28)])
  | .applicationConfiguration reg => some (constr 2 [registry reg])
  | .locator reg => some (constr 5 [registry reg])
  | _ => none

def hexDigit (c : Char) : Option Nat :=
  if '0' ≤ c ∧ c ≤ '9' then some (c.toNat - '0'.toNat)
  else if 'a' ≤ c ∧ c ≤ 'f' then some (c.toNat - 'a'.toNat + 10) else none

/-- The bytes of a lowercase hex string. -/
partial def hexBytes (s : List Char) : Option (List Nat) :=
  match s with
  | [] => some []
  | a :: b :: rest => do
    let x ← hexDigit a
    let y ← hexDigit b
    let tail ← hexBytes rest
    pure ((x * 16 + y) :: tail)
  | _ => none

def number (bytes : List Nat) : Nat := bytes.foldl (fun acc b => acc * 256 + b) 0

def field (j : Json) (name : String) : Except String Json := j.getObjVal? name

def hexField (j : Json) (name : String) : Except String (List Nat) := do
  let s ← (← field j name).getStr?
  match hexBytes s.toList with
  | some bytes => pure bytes
  | none => throw s!"{name} is not hex"

/-- The registry of a vector, when its policy is 28 bytes and its name 32. -/
def registryOf (j : Json) : Except String (Option TokenId) := do
  let policy ← hexField j "policy"
  let name ← hexField j "name"
  if policy.length == 28 && name.length == 32 then
    pure (some ⟨number policy, number name⟩)
  else pure none

/-- One vector: `none` when outside the model's widths, else whether the codec gives the table's bytes. -/
def check (v : Json) : Except String (String × Option Bool) := do
  let id ← (← field v "id").getStr?
  let role ← (← field v "role").getStr?
  let input ← field v "input"
  let expected ← hexField v "preimage"
  let preimage? : Option Preimage ← match role with
    | "state" => do
      let seed ← field input "seed"
      let tx ← hexField seed "transactionId"
      let index ← (← field seed "outputIndex").getNat?
      let application ← hexField input "application"
      if tx.length == 32 && application.length == 28 then
        pure (some (.state ⟨number tx, index⟩ (number application)))
      else pure none
    | "locator" => do
      pure ((← registryOf (← field input "registry")).map Preimage.locator)
    | "configuration" => do
      pure ((← registryOf (← field input "registry")).map Preimage.applicationConfiguration)
    | _ => pure none
  match preimage? with
  | none => pure (id, none)
  | some p => pure (id, (codec p).map (· == expected))

end PreimageCodecCheck

open Lean PreimageCodecCheck in
def main (args : List String) : IO UInt32 := do
  let [path] := args | IO.eprintln "usage: PreimageCodecCheck TABLE.json"; return 2
  let text ← IO.FS.readFile path
  let table ← IO.ofExcept (Lean.Json.parse text)
  let vectors ← IO.ofExcept ((← IO.ofExcept (field table "vectors")).getArr?)
  let mut checked := 0
  let mut skipped := 0
  let mut bad := 0
  for v in vectors do
    match check v with
    | .error why => IO.eprintln s!"PreimageCodecCheck: {why}"; return 1
    | .ok (id, none) => skipped := skipped + 1; IO.println s!"skip {id}"
    | .ok (id, some true) => checked := checked + 1; IO.println s!"ok   {id}"
    | .ok (id, some false) => bad := bad + 1; IO.println s!"BAD  {id}"
  IO.println s!"preimage codec: {checked} checked, {skipped} outside the model's roles or widths, {bad} mismatching"
  if checked == 0 || bad != 0 then return 1 else return 0

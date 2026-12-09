# Sign a staged bundle and send it

Sources: the help of `singular wallet sign`, the help of `singular bundle-check`, the help of `singular submit`, `docs/singular-node.md` "Signing a write elsewhere, or from your vault".

A write command given `--wallet-address ADDR --bundle FILE` instead of a vault stages its unsigned transactions into the bundle file and sends nothing; the receipt's outcome is `waiting-for-signatures` and the exit status is 19 (expected). `FILE` must not exist.

## 1. Read the bundle (an asset)

Open it and tell the person: how many bodies, each one's step and identity, each deadline, the signer address. Compare the signer with the person's address. A body whose deadline has passed is refused later: stage again.

## 1b. Check it against the chain (reads; the person runs it)

```sh
singular bundle-check bundle.json --koios-url "$KOIOS_URL" --network-magic 42 --receipt report.json
```

Reads the tip, the protocol parameters and the outputs the bodies name through the provider, checks every transaction in the bundle's order (ten checks each: inputs resolved, inputs unspent, minimum fee, script integrity, signed size, execution budget, collateral, balance, payer, validity) and prints one JSON report. It opens no key and sends nothing. Exit 0 when every check of every transaction passes, 1 when one fails (do not sign it), 2 for a command line it refused or a bundle or chain it could not read or decode. The report names each failed check with the numbers behind it; read it to the person.

## 2. Sign (opens the vault; the person runs it)

```sh
singular wallet sign bundle.json --vault alice.vault --passphrase-fd 3 --out witnesses 3<passphrase-file
```

Writes one `.witness` file per transaction, named by its identity, created exclusively; prints one `signed IDENTITY, deadline N, among K signer addresses` line each. It is offline: no provider setting is read. Exit 0, 1 when the bundle was refused (identities, deadlines or signers disagree, or this vault's address is not among the signers: nothing is written), 2 for a command line it refused.

## 3. Send (spends)

```sh
singular submit bundle.json --witnesses witnesses --koios-url "$KOIOS_URL" --network-magic 42 --receipt receipt.json
```

Each witness file, or each `.witness` file of a directory, is matched to its transaction by signature; every check runs before the first send; the transactions the chain does not hold are sent in the bundle's order, each confirmed before the next. The receipt is printed as JSON (and written to `--receipt FILE`, which you may then read). An uncertain answer stops the run as partial (15) and nothing is sent again; running it again sends only the rest. Exit statuses: `exit-codes-and-refusals.md`.

# Sign a staged bundle and send it

Sources: the help of `singular wallet sign`, the help of `singular bundle-check`, the help of `singular wallet submit`, `docs/wallet.md`, `docs/singular-node.md` "Signing a write elsewhere, or from your vault".

A write command given `--wallet-address ADDR --bundle FILE` instead of a vault (`--signing-key-vault`) stages its unsigned transactions into the bundle file and sends nothing; the receipt's outcome is `waiting-for-signatures` and the exit status is 19 (expected). `FILE` must not exist. `ADDR` must be of the network that `--network-magic` names.

`ADDR` is an address of the network with a payment key, with or without a stake part; a pointer or bootstrap address is refused. The write pays from that address's own outputs: see "Which addresses the commands take" in `docs/singular-node.md`.

## 1. Read the bundle (an asset)

Open it and tell the person: how many bodies, each one's step and identity, each deadline, the signer address. Compare the signer with the person's address. A body whose deadline has passed is refused later: stage again.

## 1b. Check it against the chain (reads; the person runs it)

```sh
singular bundle-check bundle.json --koios-url "$KOIOS_URL" --network-magic 42 --receipt report.json
```

Reads the tip, the protocol parameters and the outputs the bodies name through the provider, checks every transaction in the bundle's order (ten checks each: inputs resolved, inputs unspent, minimum fee, script integrity, signed size, execution budget, collateral, balance, payer, validity) and prints one JSON report. It opens no key and sends nothing. Exit 0 when every check of every transaction passes, 1 when one fails (do not sign it), 2 for a command line it refused or a bundle or chain it could not read or decode. The report names each failed check with the numbers behind it; read it to the person.

## 2. Sign (opens the vault; the person runs it)

```sh
singular wallet sign bundle.json --signing-key-vault alice.vault --passphrase-fd 3 --out witnesses 3<passphrase-file
```

Writes one detached witness file per transaction of the bundle, into the directory `--out` names (the bundle's own directory when it is not given). It is offline: the bundle names its network. Exit 0; 25 when it refused the bundle and wrote no witness file, or wrote some it could not remove; 1 for a command line it could not read (`docs/wallet.md`, "Exit statuses").

## 3. Send (spends)

```sh
singular wallet submit bundle.json --witnesses witnesses --koios-url "$KOIOS_URL" --network-magic 42 --receipt receipt.json
```

`--witnesses PATH` is a witness file `sign` wrote, or a directory of them, given once for each. The transactions the chain does not hold are sent in the bundle's order, each confirmed before the next. The receipt is printed as JSON (and written to `--receipt FILE`, which must not exist and which you may then read). Running it again sends only the rest; an uncertain answer stops the run as partial (15). Exit statuses: `exit-codes-and-refusals.md`.

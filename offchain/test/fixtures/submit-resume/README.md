# Answers for sending a bundle again

A registry deployment stopped after its first two bodies were confirmed and
was sent again. These files are what its tests serve to the submitter.

Recorded from the public preprod Koios (read calls only) on 2026-12-05,
with the signed bundle of the deployment. The bundle is the first three of the
nine bodies of the real deployment, with their real witnesses.

- `bundle.json`, `witness/`: the real bundle (three bodies) and the real
  detached witnesses of those bodies. The witness files are named
  `<transaction id>.witness`, the name the submitter looks for.
- `tx_status.json`: the `tx_status` rows read 17 seconds before the rerun:
  bodies 1 and 2 confirmed (5 and 4 confirmations), body 3 not seen.
- `tx_info.json`: the `tx_info` rows of bodies 1 and 2 and of the funding
  transaction. Trimmed: the `plutus_contracts` member (script bytecode) is
  left out; no decoded member is changed.
- `address_utxos.json`: the funding address's outputs of the funding
  transaction still unspent at the rerun (outputs 0 and 3). Trimmed: outputs
  the landed bodies created at that address are left out, as are outputs
  created after the rerun.

Not recorded:

- `funding-tx.hex`: the funding transaction, whose bytes the submitter asks
  for to read the outputs its bodies spend. Its body is rebuilt from the
  `tx_info` row (three inputs, six outputs to the recorded addresses, the fee
  and the upper validity bound) and hashes to the recorded transaction id
  `f527ad3434253bb34055b7755126543b011a31beb3ce5d4d932219edbdabaa65`, so it
  is the body that was on the chain. The witnesses were not recorded and are
  left empty.
- The tip, the block of a body sent during a test, and every answer to a
  submission are written by the test that serves them.

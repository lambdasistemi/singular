# Functions model

- Session field `outputStatus`: argument `references :: NonEmpty TxIn`; result
  `m (Either ReadFailure (Evidenced w [(TxIn, OutputStatus)]))`.
- Chained view: a pure answer function taking the staged transactions, the requested references and
  the chain's answer for the references the staged transactions do not decide; result
  `m (Either ReadFailure [(TxIn, OutputStatus)])`.
Other new names are the commit owner's, inside the modules listed in modules-model.md.

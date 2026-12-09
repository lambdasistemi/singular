# Plan

One behaviour slice, OWNER topology: one commit owner, one persistent mute auditor.

1. **RED**: the backend contract suite and the unit suites state the requirements of spec.md and fail
   on the base because the read does not exist (a compile failure alone is not RED: each row must
   name the requirement it checks and fail for its absence once the interface compiles with an
   unimplemented read).
2. **GREEN**: interface addition, Koios provider, private facade endpoint support, provider trace,
   chained view, every test stub of the session.
3. **Recorded Koios response** for the fields used (read-only request to a public Koios service).

Strategy constraints:
- The consumer is found through the provider's existing transport only; no new chain client, no
  node socket outside the private facade.
- Single-threaded; no new mutable cell without the input-output ownership census entry.
- The read is a new field of the session record, appended last; the existing output read is not
  changed. Sibling lanes 851 and 852 also add session fields; conflicts are resolved by a signed
  merge of origin/main, never a force push.

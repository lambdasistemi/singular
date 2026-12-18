# Plan

Class: changes behaviour (what a command reports and journals after a submission). OWNER topology.

Base: origin/main 1475d69c1. Branch fix/854-submission-evidence. One PR, two slices, each bisect-safe.

## Slice 1: attempts, unanswered attempts, uncertain refusal, returned id

The shared result type gains the submission record (data model); the Koios client counts requests sent and unanswered
attempts from its transport's exchange; the Koios provider maps them; every other provider and stub reports one attempt;
the session and the signed-bundle command classify from the record; the session journal records the evidence.

## Slice 2: redirect recorded, not followed

The transport stops a submission at a redirect (the fix issue 819 describes) and the result names the redirect. Depends on
the desk's ruling on issue 819's unpushed candidate (question Q-001). Slice 1 does not wait for it.

## Live boundaries

No live chain write. Tests run against loopback HTTP stand-ins and scripted transports; the devnet end-to-end lanes run in
hosted CI.

## Overlaps

- PR 837 (issue 836) adds `SubmitUndelivered` to the same type: whichever merges second takes the other by a signed merge
  of origin/main; both constructors stay.
- Issue 819: the redirect slice. Ruling pending.
- Issue 835's branch rewrites the signed-bundle receipt; this ticket touches only the classification lines of
  `Submit.hs`.
- Issue 389 implements the provider interface for a live Koios client; it implements the submission record defined here.

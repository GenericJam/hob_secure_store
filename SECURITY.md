# Security policy

## Reporting a vulnerability

Report it privately on GitHub with
[**Report a vulnerability**](https://github.com/GenericJam/hob_secure_store/security/advisories/new)
(the repository's Security tab), or email **genericjam@gmail.com** with
`[hob_secure_store security]` in the subject. Please don't open a public issue, pull
request or discussion for a vulnerability.

Include what you can of:

- the hob_secure_store version or commit, your OS, and on Linux which password store
  you use;
- steps or a proof of concept that reproduce it, with a made-up secret;
- what it lets an attacker do.

The same address covers `hob`, `hob_dev` and `hob_new`. If a problem spans several of
them, send one report.

## What happens next

- I acknowledge reports within 7 days.
- I confirm or rule out the issue, then fix it.
- Once the fix is published, I publish a GitHub security advisory that credits
  you, unless you'd rather not be named.
- Please keep the details private until the fix is released, or for 90 days
  after your report, whichever comes first. If a fix needs longer, I'll tell you
  why and we'll agree on a date.

## Supported versions

Nothing has been released yet. Until 1.0, fixes go into the next release only.

## Scope

**In scope:**

- A stored value, or part of one, in an error, a log line, `status/0`, a self-test's
  answer or a file that this package writes.
- A value sent over D-Bus unencrypted.
- A value written anywhere but the system's store.
- One app's entry returned to another app with a different `service`.
- Memory errors in the native code.

**Not vulnerabilities on their own:**

- Other programs of the same person reading what the store lets them read, a GNOME
  Keyring with an empty password, and a value that the app itself logs. The README
  says what the package can't prevent.
- Bugs in a password store, Erlang/OTP, Elixir, the operating system or a third-party
  library. Report those upstream. Do tell me if this package needs to move to a fixed
  version.

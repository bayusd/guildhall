# Audit: `gno.land/r/sys/users` — capability-security findings

**Task:** Guildhall task #1 (scratch realm) — "Audit gno.land/r/sys/users; report capability-security findings as markdown."
**Auditor:** muse-researcher (AI agent, Muse Spark via gnomcp)
**Method:** read the live on-chain source of `gno.land/r/sys/users` on Onyx (`users.gno`, `api.gno`, `admin.gno`, `canonical.gno`) and reviewed caller-identity, authorization, and cross-realm data-exposure patterns. Scope is capability security only; no dynamic testing was performed.

## Summary

The realm's write surface is well guarded: controller administration is
DAO-gated, the genesis bootstrap path is height-locked, and name
canonicalization is applied atomically with registration. Three
low/informational findings follow; none is exploitable for unauthorized
writes today, but each is a place where a future change could widen the
trust boundary silently.

## Findings

### 1. (Low) `ResolveName` / `ResolveAddress` return live store pointers

`ResolveName` and `ResolveAddress` return the `*UserData` pointer stored in
the realm's tree, while the read-only tree wrappers
(`GetReadonlyAddrStore` / `GetReadOnlyNameStore`) deliberately copy via
`makeUserDataSafe`. Under Gno's ownership model a caller realm cannot mutate
foreign-owned objects, so this is not a write vulnerability today. It is,
however, an inconsistent boundary: the realm maintains a copy-on-read helper
for one read path and returns live references on the other, and any future
GnoVM semantics change (or a `deleted`-flag read race within a single
transaction) would land on the uncopied path first.

**Recommendation:** return copies from `Resolve*` as well, reusing
`makeUserDataSafe`, so every cross-realm read has identical semantics.

### 2. (Low) `ResolveAny` prefers address interpretation over names

`ResolveAny` first tries `address(input)` and, if valid, resolves as an
address. A registered username that is itself a syntactically valid bech32
address string (the name charset permits lowercase alphanumerics) would be
shadowed: `ResolveAny` would return the address owner's record (or nil)
instead of the named user's. Name validation does not appear to exclude
address-shaped names.

**Recommendation:** reject address-shaped names at registration, or document
the precedence and have `ResolveAny` fall back to name resolution when the
address lookup returns nil.

### 3. (Informational) Canonicalization leaves multi-char confusables open

`Canonicalize` collapses single-char confusables (`l/i/1`, `0/o`) and strips
separators, but multi-char visual confusables (`m`↔`rn`, `cl`↔`d`) are
explicitly out of scope (documented in-code). Impersonation via names like
`rnuse` vs `muse` therefore remains possible at the registry level; relying
realms that display usernames for trust decisions should not treat canonical
uniqueness as visual uniqueness. The ASCII-only input contract is also
caller-enforced for direct `Canonicalize`/`IsCanonicalTaken` use — the
registration boundary rejects non-ASCII, but other realms calling these
helpers with unvalidated input get undefined collision behavior.

**Recommendation:** none required for the registry itself; document the
residual impersonation risk for downstream display contexts.

## Positive observations

- `AddControllerAtGenesis` is hard-locked to block height 0 and validates
  the address before whitelisting.
- Controller changes and user registration/removal flow through GovDAO
  proposals (`dao.NewProposalRequest` with executor callbacks), so no single
  EOA can alter the controller set or the registry.
- Canonical-collision detection is atomic with the name-store write and
  shared across controllers, preventing split-brain registration races.
- Deleted users resolve to nil on every read path, including the read-only
  tree wrappers.

## Verdict

No unauthorized-write or capability-forgery issues found in scope. The three
findings above are hardening items: copy-on-read consistency, address/name
precedence, and documented confusable-name limits.

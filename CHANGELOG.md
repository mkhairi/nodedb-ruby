# Changelog

All notable changes to `nodedb-ruby` are recorded here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Pre-`1.0` alpha line: APIs may change between alpha releases without
deprecation. Bump `N` in `0.1.0.alpha.N` for any user-visible change.

## [Unreleased]

### Documentation

- `NodeDB::SQL::Vector.search` tells that `IS NOT NULL` on the vector column can
  find nothing on the vector engine on every tested build, not only on older ones.
- `NodeDB::SQL::Vector.search` names `7c735b314` as the build that no longer
  returns rows without a vector that a filter by primary key does not match, and
  that gives NULL instead of NaN as their distance.

## [0.1.0.alpha.24] — 2026-12-30

Tracks NodeDB upstream 0.7.2 at `38d9d9f91`. Requires NodeDB upstream
`main` at `6dc90172e` or newer.

### Fixed

- `NodeDB::Native::Connection.connect` with `database: nil` now logs in. NodeDB
  selects the default database of the login, or else `default`. Before, the
  login failed with `Invalid marker: 192`.

### Documentation

- `NodeDB::SQL::Vector.search` tells how to leave out rows without a vector.
  NodeDB `38d9d9f91` returns them, also when a filter by primary key does not
  match them.

## [0.1.0.alpha.23] — 2026-12-25

Tracks NodeDB upstream 0.7.2 at `6dc90172e`. Requires NodeDB upstream
`main` at `6dc90172e` or newer.

### Fixed

These fixes are for the `:native` transport.

- A request that NodeDB cannot decode now raises `NodeDB::QueryError` with the
  code and the message of the server. Before, the call waited forever. A Hash
  parameter with an Integer key is one such request. The connection stays open
  and in its transaction.
- When NodeDB ends a session, for example with `KILL SESSION`, the next call
  still raises `NodeDB::ConnectionError` and closes the connection, but the
  message now has the code and the reason of the server. After a request of
  several MB the reason can still be missing.
- A parameter that the client cannot encode, such as `2**64`, still raises
  `RangeError`, but no longer closes the connection.
- A request over 16 MiB raises `NodeDB::QueryError` with its size and the
  limit. The client sends nothing, and the connection stays open.
- Threads can share a connection. They take turns, one request at a time.
  Before, they read the responses of each other. They still share one
  transaction, so use `NodeDB::Pool` for separate transactions.
  A request from a signal handler raises `ThreadError`. `close` still works
  there.
- `connect_timeout` is now one deadline for the TCP connect, the handshake and
  the login. Before, a server that stalled at the login blocked `connect`
  forever.
  A stalled TCP connect raises `NodeDB::ConnectionError`. A stalled handshake
  or login raises `NodeDB::TimeoutError`.

## [0.1.0.alpha.22] — 2026-12-24

Tracks NodeDB upstream 0.7.2 at `c813428a0`. Requires NodeDB upstream
`main` at `c813428a0` or newer.

### Security

- `SQL::Graph.algo` wrote option text into the SQL as it was, so text from
  user input was able to change the statement or add another one. The options
  are now quoted or checked, see Fixed. Every version up to
  `0.1.0.alpha.21` is affected. Upgrade if your app passes user input to
  `algo` or to the `graph_algo` helper of an adapter.

### Fixed

- `SQL::Graph.algo` now quotes `from:`, `source:` and `edge_label:`. Pass the
  plain id or label, such as `from: "alice"`. An id with a space or a quote
  now works. Breaking: a value that the caller quoted is now quoted twice and
  matches no node, so remove the quotes. `nil`, a Hash or an Array for one of
  them raises `ArgumentError`.
- Every other scalar option of `SQL::Graph.algo` must be a number or a bare
  word: letters, digits, `_`, `.`, `+` and `-`, without `--`. `nil`, `true`
  and `false` raise `ArgumentError`. Breaking: a JSON String for
  `personalization:` raises, so pass a Hash. The algorithm name and the
  option names must be plain identifiers, or `ArgumentError` is raised.

## [0.1.0.alpha.21] — 2026-12-23

Tracks NodeDB upstream 0.7.2 at `8cd9ba422`. Requires NodeDB upstream
`main` at `8cd9ba422` or newer.

### Fixed

- `SQL::Spatial.bbox_filter` now returns
  `ST_Intersects(column, ST_MakeEnvelope(...))`. NodeDB rejects the old
  `&&` operator, so every query with the filter failed. The envelope no
  longer takes an SRID argument. A point on the edge of the box matches.
  NodeDB tests a line or polygon by its real shape, not by its bounding
  box, so the filter can return fewer rows than PostGIS `&&`.

## [0.1.0.alpha.20] — 2026-12-18

Tracks NodeDB upstream 0.7.1 at `8fd197474`. Requires NodeDB upstream
`main` at `8fd197474` or newer.

### Removed

- The `:native` transport no longer sets `TCP_QUICKACK` before each read.
  NodeDB on `8fd197474` sends the payload without waiting for a delayed
  ACK. On an older build, a `:native` query takes about 40 ms longer on
  Linux.

## [0.1.0.alpha.19] — 2026-12-17

Tracks NodeDB upstream 0.7.1 at `cfcd03ddc`. Requires NodeDB upstream
`main` at `7e636b3ff` or newer.

### Fixed

- `SQL::Graph.algo` no longer fails for a `personalization:` name with `}`,
  or with `'` or `{` when another option follows, such as `o'neil`. The
  builder writes quotes, braces, brackets and opening parentheses inside
  JSON strings as `\u` escapes, because NodeDB reads the plain characters
  as syntax.

## [0.1.0.alpha.18] — 2026-12-16

Tracks NodeDB upstream 0.7.1 at `1db539229`. Requires NodeDB upstream
`main` at `7e636b3ff` or newer.

### Fixed

- On Linux, a `:native` query no longer waits about 80 ms for delayed TCP
  ACKs. The client sends each frame in one write and sets `TCP_NODELAY`. It
  also ACKs the server's split replies at once. `SELECT 1` on loopback takes
  0.4 ms, and took 82 ms before.

## [0.1.0.alpha.17] — 2026-12-16

Tracks NodeDB upstream 0.7.1 at `7e636b3ff`.

### Changed

- Requires NodeDB upstream `main` at `7e636b3ff` (0.7.1) or newer. Until
  NodeDB 1.0, this gem supports only the latest NodeDB build.

### Removed

- `Collection.create` no longer maps `engine: :fts` to `document_strict`.
  Breaking: NodeDB has no `fts` engine and rejects the statement. Use
  `engine: :document_strict` with `SQL::FTS.create_index`.
- `Schema.normalize` no longer merges duplicate DESCRIBE rows for one column.
  NodeDB sends one row for each column.

## [0.1.0.alpha.16] — 2026-12-16

Tracks NodeDB upstream 0.7.1 at `7e636b3ff`.

### Fixed

- `SQL::Vector.search` with `filter:` returns the distance on a schemaless
  collection with no vector index (#67). It emitted `SELECT *`, and NodeDB
  adds no `distance` column to that without an index. It now selects
  `vector_distance(...) AS distance`. `_surrogate` still needs the index.

## [0.1.0.alpha.15] — 2026-12-14

Tracks NodeDB upstream 0.7.0-dev at `cab3268e4`. The own suite runs on
`05905cb68`. The AR adapter suite exercises these fixes on `cab3268e4` over
pgwire and native.

### Fixed

- `TypeMap.resolve` strips the constraints DESCRIBE writes after a type
  before the lookup: `NOT NULL`, `NULL`, `DEFAULT ...`, `PRIMARY KEY` and
  `GENERATED ...`, in any case. Before, a constrained type resolved to text
  unless a `(` ended the type name, as in `VARCHAR(20) NOT NULL`. Effects
  through the AR adapter:
  - `Model.create!` works on a table made with `t.timestamps`.
  - A bigserial `id` reflects as `bigint`.
  - A timeseries `NOT NULL` column reflects as its real type. (#66)
- `DOUBLE PRECISION`, `TIMESTAMP WITH TIME ZONE` and
  `TIMESTAMP WITHOUT TIME ZONE` resolve to their pg types. They resolved
  to text before.
- Native transport: a timestamp or timestamptz cell decodes to the ISO 8601
  text pgwire returns, such as `2026-12-14T11:57:54.035792Z`. The decoder
  returned `[<microseconds>]`, an Array. Through the AR adapter, a native
  model read of a `t.timestamps` column now returns a `Time`. A pre-epoch
  value with a fraction differs from pgwire's text. The native value is
  the instant stored. pgwire renders it late by up to two seconds:
  `20:17:40.5` reads as `20:17:41.500000Z`. (#69)
- Native transport: a numeric cell decodes to the text pgwire returns,
  such as `-0.50`, with the scale kept. Before, the decoder returned the 16 raw
  rust_decimal bytes. Through the AR adapter, a native model read of a
  `t.decimal` column returned `0.0` for every value. It now returns the
  stored `BigDecimal`. (#71)

## [0.1.0.alpha.14] — 2026-12-13

Tracks NodeDB upstream 0.7.0-dev at `05905cb68`.

### Changed

- Requires Ruby 4.0 or later. Breaking: Bundler refuses the gem on Ruby 3.x. (#63)

### Fixed

- Native transport: a geometry cell decodes to GeoJSON text holding the
  same object as the pgwire value (sorted keys, Z as the third number of
  each position, M dropped, a `crs` member for any SRID other than 4326).
  The decoder returned the SRID integer (`4326`) in place of the geometry.
  The text can differ from pgwire in float notation: a coordinate below
  `1e-6` reads `0.0000001` on native and `1e-7` on pgwire. Compare parsed
  values, never the raw strings. (#64)

## [0.1.0.alpha.13] — 2026-12-09

Tracks NodeDB upstream 0.7.0-dev at `0a23cba1a`.

### Fixed

- `SQL::Vector.search` with `filter:` emits
  `SELECT * FROM <table> WHERE (<filter>) ORDER BY vector_distance(...) LIMIT k`.
  alpha.12 emitted `SEARCH ... USING VECTOR(...) WHERE <filter>`, which
  NodeDB rejects with a parse error, so every filtered search failed.
  The unfiltered `SEARCH` form is unchanged. (#61)

## [0.1.0.alpha.12] — 2026-12-07

Tracks NodeDB upstream 0.7.0-dev at `c8d9071f0`.

### Added

- `read_timeout:` on the native transport. A read past the deadline
  raises `NodeDB::TimeoutError`, a `NodeDB::ConnectionError` subclass.
  The default is no timeout. (#53)

### Changed

- `SQL::Graph.traverse` with the default `:both` returns inbound
  neighbours too, so it returns more rows than alpha.11. (#58)
- `SQL::Graph.traverse` raises `ArgumentError` on an unknown direction.
  It also accepts `:in` and `:out`, in any case. (#58)
- Native connect wraps every socket error in `NodeDB::ConnectionError`.
  `connect_timeout:` bounds the handshake read. (#53)
- The `connection_pool` floor is `>= 2.5.4`. (#53)

### Fixed

- `SQL::Graph.traverse` emits `DIRECTION in`, `out` or `both`.
  `:inbound` and `:outbound` no longer fail with a parse error. (#58)
- The native transport skips response frames from an earlier request.
  A streamed response that ends in an error frame raises
  `NodeDB::QueryError` instead of returning truncated rows. A request
  that fails mid-read closes its socket, and `NodeDB::Pool` drops that
  connection. (#53)
- `SQL::Timeseries.epoch_ms` keeps milliseconds, so `since` and
  `until_time` boundaries are exact. (#54)
- `SQL::Vector.search` raises `ArgumentError` on a nil, non-numeric,
  NaN, infinite or empty embedding. It no longer searches on `0.0`.
  (#54)

### Security

- `SQL::Timeseries.time_bucket` no longer allows SQL injection through
  the interval or `as:`. It raises `ArgumentError` unless the interval
  holds only digits, letters and spaces and `as:` is a bare identifier.
  `1.5h` now raises. (#54)
- `protocol: :native` refuses to connect when `sslmode` is `require`,
  `verify-ca` or `verify-full`, or when `sslcert`, `sslkey` or
  `sslrootcert` is set. It raises `NodeDB::ConnectionError` instead of
  connecting in cleartext. (#55)
- `NodeDB::Native::Connection#inspect` no longer prints the password.
  (#55)

### Removed

- `SQL::KV` and its only builder, `set_ttl`. It emitted
  `UPDATE ... SET ttl`, which upstream rejects. Write the TTL with the
  value instead. Breaking: `activerecord-nodedb-adapter` alpha.13 and
  `sequel-nodedb-adapter` alpha.8 raise `NameError` in `kv_set(ttl:)`.
  (#58)

## [0.1.0.alpha.11] — 2026-11-07

Tracks NodeDB upstream 0.7.0-dev at `4b7784861`.

### Changed

- `SQL::Graph.traverse` requires `in_collection:` and renders
  `GRAPH TRAVERSE IN <coll>`, because upstream rejects the form without
  `IN`.
- The default timeseries column is `timestamp TIMESTAMP TIME_KEY`.

### Fixed

- `Collection.create` emits `flags:` as `WITH (name=true)`, because
  upstream ignores free-standing `BITEMPORAL` and `APPEND_ONLY`. A
  collection created with the old flag is not bitemporal and must be
  recreated.
- Fuzzy full-text search passes `fuzzy => true`, because upstream rejects
  the old third argument.
- `Schema.normalize` hides the synthetic `document JSON` row of a
  schemaless collection.

## [0.1.0.alpha.10] — 2026-07-20

Tracks NodeDB upstream v0.4.0 final at `eea86b279`.

### Added

- `Native::Connection#connection_parameters` — exposes the connect
  params (host, port, database, username, password, connect_timeout)
  so downstream adapters can implement `reset`-style reconnects.

### Fixed

- `SQL` WITH-clause option values escape embedded quotes; option keys
  are validated.
- `TypeMap.resolve` falls back to text on a nil/empty type name
  instead of raising.

### Tooling

- Gemspec ships `LICENSE.md`, uniform metadata, `rubygems_mfa_required`.
- CI matrix adds Ruby 4.0.
- Daemon-independent unit specs for SQL builders, TypeMap, and Pool.

## [0.1.0.alpha.9] — 2026-07-08

Tracks NodeDB upstream `main` at `8e84501a`.

### Changed (breaking)

- `SQL::Graph.delete_edge` now requires `in_collection:` and renders
  `GRAPH DELETE EDGE IN <collection> ...` — current upstream rejects
  the IN-less form with a parse error (same syntax change that
  previously hit `insert_edge`). (#31)

### Added

- `Schema.normalize(rows, internal:)` — pure, connection-free
  normalization of raw DESCRIBE hashes for adapters that fetch
  DESCRIBE through their own connection machinery; `Schema.columns`
  delegates to it. (#32)

### Tooling

- Daemon-less GitHub Actions CI (Ruby 3.2 + 3.4; integration specs
  skip). (#33)
- standardrb baseline, all offenses fixed, CI-gated. (#34)

## [0.1.0.alpha.8] — 2026-07-08

Tracks NodeDB upstream `main` at `8e84501a` (unchanged since alpha.7).

### Added

- `NodeDB::Pool` — thread-safe connection pool over either transport
  (wraps the `connection_pool` gem; lazy connect; `with` / `exec` /
  `reload` / `shutdown`). (#27)
- `NodeDB::Streaming.each_row` — row-at-a-time result iteration via
  libpq single-row mode for large vector / FTS / timeseries scans;
  Enumerator form; early break cancels and drains, connection stays
  usable. `:pg` transport only. (#28)
- `NodeDB::Schema.columns` / `.collections` — typed DESCRIBE
  introspection: raw + pg types, oid, nullable, primary-key collapse
  of DESCRIBE's duplicate rows, `__`-internal filtering. (#29)

### Dependencies

- New runtime dependency: `connection_pool >= 2.4`.

## [0.1.0.alpha.7] — 2026-07-07

Tracks NodeDB upstream `main` at `8e84501a` (post-v0.3.0), which
unified the CREATE COLLECTION engine-clause code paths (BUG-027
fixed).

### Removed

- `SQL::Collection.create` per-flag engine-spelling picker: the
  builder now emits the single `WITH (engine=..., <options>)` form
  for every engine/flag combination, BITEMPORAL included (#25).
  Reverts the alpha.6 workaround below.

## [0.1.0.alpha.6] — 2026-07-04

Tracks NodeDB upstream `main` at `f8a4df44` (post-v0.3.0).

### Fixed

- `SQL::Collection.create` emits the `ENGINE = <engine>` suffix for
  BITEMPORAL collections and keeps `WITH (engine=...)` for everything
  else — the two spellings diverge upstream (BUG-027): the WITH form
  plus the BITEMPORAL flag builds a broken schema (#18).

### Documentation / tests

- README refreshed for the upstream response-shaping rework: BUG-018
  resolved (`:native` at result-shape parity with pgwire; schemaless
  `SELECT *` projects flat columns), BUG-030 GROUP BY alias-drop
  caveat added; `:pg` stays the primary transport pending the official
  SDK (#21). Known-issues list trimmed to the latest upstream only
  (#19).
- Stale specs aligned with current behaviour: BITEMPORAL builder
  expectation (ENGINE suffix) and the native round-trip now asserting
  projected columns instead of the `{data,id}` blob (#20).

## [0.1.0.alpha.5] — 2026-06-07

NodeDB v0.3.0 (commit `25040fdf`) compatibility release. Adds SQL
builders for three new pgwire-exposed surfaces and a defensive option
encoder for the existing graph DSL.

### Added
- `NodeDB::SQL::Graph.stats(collection:, verbose:, as_of:)` — renders
  `SHOW GRAPH STATS [<collection>] [VERBOSE] [AS OF SYSTEM TIME <ms>]`
  for NodeDB v0.3.0's persistent O(1) graph-stats counters. Collection
  is treated as a pre-quoted literal, consistent with the other
  `SQL::Graph` builders. (#14)
- `NodeDB::SQL::Collection.create` accepts a `flags:` keyword for
  NodeDB v0.3.0's free-standing column-list modifier keywords:
  `BITEMPORAL`, `APPEND_ONLY`, `HASH_CHAIN`. Flags are uppercased and
  joined into the same parens as the column list. (#15)

### Changed
- `NodeDB::SQL::Graph.algo` now JSON-encodes Hash and Array option
  values via `JSON.generate`. Motivating case: NodeDB v0.3.0's
  `PERSONALIZATION { "alice": 1.0 }` clause on `GRAPH ALGO PAGERANK`
  rejected Ruby's `{"alice"=>1.0}` hash-rocket form. Scalar options
  are unaffected. (#13)

### Internal
- Seeded `spec/sql/` with focused unit specs for `Graph.algo`,
  `Graph.stats`, and `Collection.create`. Suite grew from 0 SQL specs
  to 14. Downstream `activerecord-nodedb-adapter` continues to provide
  integration coverage.

## [0.1.0.alpha.4] — 2026-05-18

### Changed
- **FTS engine removed upstream.** NodeDB dropped the standalone `fts`
  engine; full-text search is now a `document_strict` collection plus a
  separate `CREATE FULLTEXT INDEX`. `NodeDB::SQL::Collection` maps
  `engine: :fts` → `engine='document_strict'` so legacy callers don't
  break.
- `NodeDB::SQL::FTS.search` no longer projects `bm25_score` or orders by
  it (`text_match()` now filters rows server-side and bm25 was unusable
  for ranking on small corpora). Emits `SELECT id … WHERE text_match()`.

### Added
- `NodeDB::SQL::FTS.create_index(name:, collection:, column:)` →
  `CREATE FULLTEXT INDEX …`.
- `NodeDB::SQL::FTS.drop_index(name)` → `DROP INDEX …` (NodeDB has no
  `DROP FULLTEXT INDEX`).

## [0.1.0.alpha.3] — 2026-05-16

### Added
- Native binary-protocol transport — no libpq / `pg` gem on this path.
  `NodeDB::Native::Connection` speaks NodeDB's MessagePack-framed native
  protocol over TCP (default port `6433`): handshake, Trust + Password
  auth, SQL/DDL, transactions, `set`/`show` params, ping, and a
  `PG::Result`-shaped `NodeDB::Native::Result` so the existing
  `NodeDB::SQL::*` builders + `NodeDB::TypeMap` work unchanged over it.
- `NodeDB::Connection.connect` gains a `protocol:` selector — `:pg`
  (default, unchanged behaviour, port 6432) or `:native` (port 6433).
- First isolated RSpec suite for this gem (unit + live-NodeDB
  integration, the latter auto-skipped when `6433` is unreachable).

### Dependencies
- Added `msgpack ~> 1.7` (native codec). `pg ~> 1.5` retained — the
  default `:pg` path and downstream adapters are untouched.

## [0.1.0.alpha.2] — 2026-05-15

### Added
- `NodeDB::SQL::Collection.create` accepts an `engine_options:` kwarg
  serialised into the `WITH (...)` clause. ([#4])

### Changed
- README and bug log refreshed against NodeDB v0.2.1 retest:
  - **BUG-004** (`DROP COLLECTION IF EXISTS` parser quirk) is now
    **resolved upstream**. `NodeDB::SQL::Collection.drop_if_exists`
    workaround is kept for compatibility with older NodeDB binaries.
  - Known issues split into _Resolved upstream_ vs _Still in play_.
    ([#8], [#9])
- `CLAUDE.md` slimmed to defer to the workspace root for shared
  branch/PR/commit conventions. ([#7])

### Docs
- Installation snippets switched to Bundler `github:` shorthand. ([#6])
- `Collection.create` `engine_options:` kwarg documented in the README
  usage section. ([#5])
- Companion packages cross-link table added.
- Bug log cross-links to the activerecord-nodedb-adapter master index.

### Internal
- Relative path references corrected after the move into `./gems/`. ([#3])

## [0.1.0.alpha.1] — 2026-05-09

Initial alpha. Framework-agnostic Ruby client and SQL builders for
NodeDB.

### Added
- `NodeDB::Connection` — pg-based connection wrapper.
- `NodeDB::TypeMap` — vector / geometry / json / uuid casting.
- `NodeDB::SQL::*` SQL builders:
  - `Collection` — `create`, `drop`, `drop_if_exists`, `show`.
  - `Vector` — `search` (`SEARCH ... USING VECTOR(col, ARRAY[...], limit)`).
  - `Graph` — `insert_edge`, `traverse`, `algo`, `delete_edge` (with
    required `IN 'collection'` clause).
  - `Timeseries` — `create`, `time_bucket`, range helpers.
  - `Spatial` — `distance`, `within_distance`, `intersects`.
  - `KV` — `set`, `get`, `delete`.
  - `FTS` — `search` (`text_match()` + `bm25_score()`).
- Upstream bug log: BUG-001 (resolved), BUG-004 (open at alpha.1).

[0.1.0.alpha.4]: https://github.com/mkhairi/nodedb-ruby/compare/v0.1.0.alpha.3...v0.1.0.alpha.4
[0.1.0.alpha.3]: https://github.com/mkhairi/nodedb-ruby/compare/v0.1.0.alpha.2...v0.1.0.alpha.3
[0.1.0.alpha.2]: https://github.com/mkhairi/nodedb-ruby/compare/v0.1.0.alpha.1...v0.1.0.alpha.2
[0.1.0.alpha.1]: https://github.com/mkhairi/nodedb-ruby/releases/tag/v0.1.0.alpha.1

[#3]: https://github.com/mkhairi/nodedb-ruby/pull/3
[#4]: https://github.com/mkhairi/nodedb-ruby/pull/4
[#5]: https://github.com/mkhairi/nodedb-ruby/pull/5
[#6]: https://github.com/mkhairi/nodedb-ruby/pull/6
[#7]: https://github.com/mkhairi/nodedb-ruby/pull/7
[#8]: https://github.com/mkhairi/nodedb-ruby/pull/8
[#9]: https://github.com/mkhairi/nodedb-ruby/pull/9

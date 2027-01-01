# AGENTS.md

Jelivo is a local-first Flutter LLM client based on Chevey339/kelivo.
The independent release targets Android and Windows x64. Other platform
sources are inherited and are not part of the current release matrix.
Use `package:Kelivo/...` with a capital K. These instructions apply across the repository.

## Start here

- Check `git status -sb` before editing. For sparse checkouts, compare `git sparse-checkout list`
  with `git ls-tree --name-only HEAD` before assuming a directory is missing from the project.
- Match [PR checks](.github/workflows/pr-check.yml) with Flutter 3.47.6 stable and Dart 3.13.x.
  [pubspec.yaml](pubspec.yaml) allows Flutter `>=3.44.9` and Dart `^3.12.1`.
  See **Building from Source** in [README_EN.md](README_EN.md) for platform prerequisites.
- From the repository root, install the three locked packages below. Use `flutter run`
  with the target device selected. For a release build, follow the
  [release guide](tool/release/README.md), including native dependencies,
  signing and the SHA-256 manifest. Every release must identify the corresponding
  Kelivo version. Preserve the Jelivo app IDs, installer identity, signing
  certificate and update URLs when merging upstream.

```sh
flutter pub get --enforce-lockfile
flutter pub get --directory tool/l10n --enforce-lockfile
flutter pub get --directory dependencies/markstream --enforce-lockfile
```

## First investigation

Start with one user action and its expected result. For example, how does a
copied message link identify a particular revision? Read
[ConversationLocation](lib/core/models/conversation_location.dart) alongside
[its parsing tests](test/core/models/conversation_location_test.dart). After
installing the dependencies above, run this check without an API key or paired device.

```sh
flutter test test/core/models/conversation_location_test.dart
```

Follow the [navigation tests](test/features/home/pages/home_location_test.dart)
to see what happens when the linked revision is no longer selected. For a bug
fix, reproduce the reported behavior in a focused test before changing the code.

## Integrating Kelivo updates

- Start an integration branch from the intended Jelivo commit. Identify the previous
  Kelivo baseline from [JelivoProject](lib/core/jelivo_project.dart) and the release
  history. Verify the target tag against the upstream remote. Kelivo and Jelivo
  can have identically named tags pointing to different commits.
- Compare the upstream changes since that baseline with Jelivo's changes over the
  same paths. Review automatic merges too, especially database migrations, backup
  filters, LAN sync, both layouts, provider defaults and platform identities.
  Run the affected Jelivo regressions alongside the upstream checks.

## Where to change behavior

| Task | Start here |
| --- | --- |
| Startup and state | [main.dart](lib/main.dart) checks pending restores and database readiness before the main UI. Follow its `MultiProvider` registrations into `lib/core/providers/`. |
| Chat and history | [Chat actions](lib/features/home/controllers/chat_actions.dart) coordinate sending and cancellation. [Message generation](lib/features/home/services/message_generation_service.dart) assembles context. `ChatService` in `lib/core/services/chat/` uses the chat database repository. |
| Model requests | Start at [ChatApiService.sendMessageStream](lib/core/services/api/chat_api_service.dart). Keep provider-specific request and response handling in `lib/core/services/api/providers/` and shared streaming logic in `lib/core/services/api/stream/`. |
| Tools and permissions | Follow `ToolHandlerService` and `ToolApprovalService` in `lib/features/home/services/`. Preserve approval and cancellation when changing MCP or workspace execution. |
| App control | For settings exposed to the `kelivo` tool, update options, validation and help in `lib/core/services/app_control/`. Keep credential values write-only. Update [manual pages](assets/app_control/manual/) and [example tests](test/core/services/app_control/manual_test.dart) when rendering changes. |
| Native workspace files | [hook/build.dart](hook/build.dart) builds `native/workspace_file.c` for `lib/core/services/workspace/workspace_file_permissions.dart`. Check both sides when changing that interface. |

Keep changes focused and buildable in small steps. Reuse existing libraries after checking
their APIs. Remove obsolete code paths and avoid speculative compatibility layers.
Check `dependency_overrides` and any local `KELIVO_PATCHES.md` before updating a vendored
package. Several are excluded in [analysis_options.yaml](analysis_options.yaml).
Keep private data, real keys, tokens, backup passwords and signing material out of logs,
fixtures and commits.

## UI and localization

- Follow [PRODUCT.md](PRODUCT.md). Keep pages and widgets under `lib/features/<feature>/`
  and desktop-specific surfaces under `lib/desktop/`. Keep I/O out of widget builds.
  Use [ResponsiveHelper](lib/shared/responsive/screen_type_helper.dart) to select separate
  desktop and mobile layouts unless the page is trivial. See `lib/features/home/pages/`.
- Reuse `lib/shared/widgets/` and `lib/shared/dialogs/`, including `SectionCard`,
  `IosFormTextField`, `IosCheckbox` and `InteractiveDrawer`. Mobile may use Flutter sheets
  or `CustomBottomSheet`. Desktop uses dialogs or inline controls. Never open a sheet on desktop.
- Use `lucide_icons_flutter` for icons and `flutter_animate` or `animations` for motion.
  Check light and dark themes, text scaling, keyboard and touch input, semantics and reduced motion.
- Author product strings in `lib/l10n/app_en.arb` and `lib/l10n/app_zh.arb` with identical
  resource keys. English owns placeholder types. Give every English key an `@key.description`
  covering location, meaning and placeholders. Update it whenever the meaning changes.
- Follow the [localization workflow](tool/l10n/README.md) for credentials, corrections
  and new locales. Inspect affected keys and tool summaries. Run from the root with Python 3.

```sh
python3 tool/l10n/translate.py status
python3 tool/l10n/translate.py sync
python3 tool/l10n/translate.py check
```

`sync` uses the configured translation service for missing or stale translations, updates
`app_zh_Hans.arb` and runs `flutter gen-l10n`. Keep `KELIVO_L10N_API_KEY` outside the repo.
Include changed ARBs, `tool/l10n/state/*.json`, native resources and generated Dart together.
`check` runs offline. Never hand-edit generated Dart or fabricate translation state.

## Persistence and recovery

- Drift tables live in [app_database.dart](lib/core/database/app_database.dart).
  Run `dart run build_runner build` to regenerate `app_database.g.dart` after DSL changes.
  A query-only change does not require a new schema version.
- For a schema change, follow **Adding a schema version** in
  [schema_migrations.dart](lib/core/database/schema_migrations.dart). Append columns in
  order and update `ChatDatabaseRepository.currentSchemaColumns`, `AppDatabase.currentSchemaVersion`
  and `AppDatabase.publishedSchemaVersions`. Add the adjacent migration step and create new indexes
  explicitly. Run the documented `dump`, `generate` and `steps` commands. Keep published
  snapshots in `drift_schemas/app_database/` immutable. Include the new snapshot,
  `schema_versions.dart` and `test/core/database/generated_schema/` changes.
- For `message_search_fts`, `AppDatabase.open` registers `kelivo_search_text` on the SQLite
  worker. In-memory search tests need `NativeDatabase.memory(setup: AppDatabase.installSearchFunctions)`.
  Reuse [the business test harness](test/support/business_test_harness.dart).
- Favorites are `extension_entity_rows` of kind `messageFavorite` keyed by message ID.
  Deleting `message_rows` does not cascade to them. Follow `deleteConversation`,
  `_deleteMessages` and `clearAllData` when adding deletion paths. Keep the startup sweep
  in `MessageFavoritesProvider` and the favorites query's join to live messages.
- Backups use `BackupProvider` and [DataSync](lib/core/services/backup/data_sync.dart).
  Archive format and database schema versions evolve independently. Preserve restore
  staging, recovery checks and user consent for newer data. Use disposable fixtures.
- For each new persisted field, decide separately whether it travels in a backup
  and in incremental sync. Check [portable data filtering](lib/core/database/backup_portability.dart)
  and the LAN change triggers. Test a change to that field alone, including the
  receiving view and a restart. Verify device-only values stay local.

## Conversation folders and search

- Folder definitions and assignments are separate [extension records](lib/core/database/conversation_folder_repository.dart)
  keyed by folder UUID and conversation ID. Respect the assistant on both rows.
  Keep removals for offline peers. Deleting a folder never deletes or unarchives
  chats. Folding is device-local and excluded from portable backups.
- Keep search filters shared by the mobile page and desktop dialog. Apply
  candidate IDs and archive state before the full-text search limit. Only the
  interactive [search controller](lib/features/search/controllers/conversation_search_controller.dart)
  can opt into archived results. Do not expose archived messages to model tools.
- Keep folder drafts independent from each assistant's ordinary new-chat slot.
  File the first persisted message and its conversation in the same transaction.
  Recheck the target on first write and on copying. A missing folder never
  justifies recreating one or dropping an unfinished draft.
- For a [summary fork](lib/core/database/chat_context_repository.dart), project
  the selected context through the requested group. Revalidate the preview
  before committing, retain the group's revisions and remap local references.
  A [location](lib/core/models/conversation_location.dart) uses stable chat and
  revision IDs. Preserve archive and version confirmations. Never record
  location URLs in recent searches or use them to infer a shared history.
- Run the sidebar list and selection tests, conversation search controller and UI
  tests, and LAN tests after changes to these paths. Include
  [folder and summary fork tests](test/core/database/folder_summary_branch_test.dart),
  [location parsing](test/core/models/conversation_location_test.dart)
  and [home navigation](test/features/home/pages/home_location_test.dart).

## LAN sync

The Android [backup page](lib/features/backup/pages/backup_page.dart) and Windows
[backup pane](lib/desktop/setting/backup_pane.dart) share [LanSyncButton](lib/features/backup/lan_sync_dialog.dart).
The manual dialog offers KLAN1 and KLAN2. [AutoLanDialog](lib/features/backup/auto_lan_dialog.dart)
manages the foreground KLAN3 pair.

### Manual backup exchange (KLAN1)

In the [default manual mode](lib/core/services/backup/lan_sync.dart) each peer exports its selected backup
scope and imports the other archive via `BackupProvider.restoreFromLocalFile` with
`RestoreMode.merge`. The two merges can finish independently.

- Keep `KLAN1` invitations single-use and limited to private IPv4 addresses. The code and
  QR contain the session key. Never log them. Authenticate before export, transfer only
  encrypted `.kbackup` files and retain receipt and merge confirmations.
- Preserve timeouts, size limits and cleanup on every exit. Allow retries only before
  merging starts. Keep the restart prompt after a successful local merge.
- Run `flutter test test/lan_sync_encrypted_test.dart test/lan_sync_reliability_test.dart`
  for encrypted exchange, stalls, slow transfers and merge failures. Network cases
  skip without a private IPv4 interface. On a trusted LAN, run `dart run test/lan_sync_smoke.dart`
  separately for synthetic exchange, wrong key, disconnect and merge failure. These
  checks use simulated restores. For restore flow changes, verify both devices
  after restart with disposable data.

### Manual incremental chat and settings sync (KLAN2 preview)

- The [engine](lib/core/services/lan/lan_chat_sync.dart) uses a separate one-use
  [TLS channel](lib/core/services/lan/lan_channel.dart). Both peers explicitly select
  the preview. Never downgrade between modes or log a code, pin, token or message.
- Compare stable IDs and the last agreed hashes. Recheck before writing and acknowledge
  only committed pages. With the negotiated mergeRows capability, identify
  versions by revision ID. Offline edits may share a version number. Remap
  incoming collisions and preserve local version choices. Keep incompatible
  in-place edits or compression histories local while merging independent rows.
  With negotiated deferRows support, pause a stale chat at a revision or page
  boundary. Never acknowledge an uncommitted page or advance its agreement.
  Skip active generations. Chat and message deletions stay local. Both peers must opt in to attachments.
  For new chats only, preserve the owner ID and import missing assistant profiles.
  Custom request overrides are sensitive. Never log them or import device grants.
  Keep existing chat owners local. The profile fallback never updates an
  existing assistant. Separately negotiated settings sync can update profiles.
- KLAN2 and KLAN3 use protocol version 2. Include [context history](lib/core/services/lan/lan_context.dart)
  in reconciliation even when no messages changed. Verify message ownership and
  compression sources before applying summaries. Without an agreed title, retain
  differing names and require verified common history before merging.
  Exchange folder definitions and removals only when both sides advertise
  folders. Transfer assignments only for reconciled chats with matching owners.
  Empty folders alone must never trigger a profile request. Full settings
  sync is independent of which chats or folders are exchanged.
- Archiving is local. In KLAN2 and KLAN3 pause the chat on both peers while
  either copy is archived. Never offer it for recovery or exchange its contents
  during that time. Recheck archive state inside writes because archiving
  preserves the chat timestamp. On restore, reconcile from the last agreement.
  KLAN1 still uses the standard backup and restore semantics.
- [Local sync metadata](lib/core/database/lan_chat_repository.dart) uses the
  `lan2:` namespace. Strip it on portable backup and reset. Refresh affected chat
  windows even on interrupted transfers. Do not show the KLAN1 restart prompt here.
- Keep [round reports](lib/core/services/lan/lan_report.dart) in memory for the
  current pair. Count incoming rows after commit and outgoing rows after the
  page receipt. Attachment traffic alone never implies a committed message.
  Resolve visible titles locally. A generic peer skip has no known cause.
  Review the [Jelivo compatibility plan](JELIVO_COMPATIBILITY.md) before release.
- Run `flutter test test/lan_chat_sync_test.dart test/features/backup/lan_sync_dialog_test.dart`.
  The paired tests need a private IPv4 interface and use separate disposable SQLite
  databases. Verify Android and Windows together before each release.

### Incremental settings (KLAN2 and KLAN3)

- Both peers must advertise `settings: 1` before exchanging settings. Keep
  protocol v2 chat interoperability with Test 06. Show the unsupported scope
  if an older peer cannot exchange settings. Retain old pair credentials but
  pause chat-only automatic grants until the user sees the new scope and resumes.
- Use the [same portable projection](lib/core/services/backup/backup_settings_validator.dart)
  as `DataSync`. Include provider accounts, models, model parameters, API keys
  and custom requests. Keep device permissions, linked directories, command
  execution grants and device-only backup state local. Do not log payloads or
  store raw settings in reports or per-peer histories.
- The [merge plan](lib/core/services/lan/lan_settings_plan.dart) compares each
  side with its own last acknowledged hashes. First contact unions model IDs,
  adds missing rows and keeps conflicting existing choices. A missing address
  in a delta is never a removal. Do not mix credentials across destinations.
  Keep assistant rows needed by retained chats, including archived chats.
- Serialize incoming writes with live edits. Recheck before committing, refresh
  [running providers](lib/core/providers/lan_settings_binding.dart), and only
  advance both histories after successful application. Settings-only edits
  must wake the pair without requiring a chat or generating an echo.
- Test `test/lan_settings_sync_test.dart`, `test/lan_settings_runtime_test.dart`
  and `test/features/provider/provider_url_forms_test.dart` with the LAN suites.
  Verify the open model picker, an already-open editor, offline edits and a
  restart with synthetic accounts. Compare the new backup scope on both devices.

### Foreground automatic sync (KLAN3)

- The [provider](lib/core/providers/auto_lan_provider.dart) owns one opt-in pair on
  Android and Windows. Keep automatic invitations separate from manual ones. Store
  only the replacement credential and link metadata in platform secure storage.
  Pause on hide, reconnect on resume and reject a changed database generation.
- The [session](lib/core/services/lan/auto_lan_session.dart) coalesces committed
  changes using temporary SQLite triggers. Suppress received writes only inside
  their own transaction. A fresh connection and periodic checks must reconcile
  both manifests, even if a notification was lost. Keep backup exclusion scoped
  to a round and release it on interruption. Local deletions stay local.
  Restore a deleted chat only after confirmation, matching the deletion timestamp,
  database generation and the paired device's advertised chat state.
- Run `flutter test test/auto_lan_sync_test.dart` with the KLAN2 tests. Verify
  foreground/background transitions, restart, pause and forget on both platforms.

## Distribution and providers

- Keep the first eight official API presets ahead of third-party services.
  The two independent 钠API sites come next. All presets and new accounts
  start disabled. Keep explicit user choices on restore or sync. Mobile and
  desktop share [preset IDs and localized names](lib/features/provider/provider_presets.dart).
  Preserve the stable keys in `SettingsProvider.builtInProviderKeysInOrder`.
- Keep the Jelivo repository, feedback, release and supporter links distinct
  from upstream Kelivo community resources. Use `JelivoProject.appIcon` on both
  About screens and in the Windows title bar and tray. The [updater](lib/core/services/update/update_manifest.dart)
  defines its own GitHub path and asset names. Match them to Jelivo Releases.
  Never carry over upstream store IDs or signing material.
- Keep [Chinese](README.md) and [English](README_EN.md) documentation aligned.
  Check [interface languages](lib/l10n/app_language.dart) separately from
  [translation presets](lib/core/models/translation_language.dart). Describe backup
  migration and live pairing limits using the [compatibility guide](JELIVO_COMPATIBILITY.md).
- For a new release, increment both version and build, update the Kelivo baseline
  and add matching Markdown and bilingual JSON notes under `docs/releases/`.
  Run `python tool/release/prepare.py` without a directory for the read-only CI
  metadata check. Keep published tags and binaries unchanged. Ship fixes in a new release.
- Check the [Windows title bar](test/desktop/jelivo_window_brand_test.dart),
  [provider presets](test/features/provider/jelivo_preset_test.dart),
  [update logic](test/core/services/update/), [update UI](test/features/update/)
  and [release metadata](tool/release/prepare.py) before publishing.

## Before submitting

- **Documentation only** — run `git diff --check` and verify changed links and commands.
  Dart analysis and Flutter tests are unnecessary.
- **Code** — run `dart format` on changed Dart files. PR checks cover `lib/`, `test/`,
  `integration_test/`, `tool/` and `dependencies/markstream/{lib,test}/`. With dependencies
  installed and `integration_test/` checked out, analyze the app from the root and
  Markstream from its own package directory.

```sh
dart analyze --fatal-infos lib test integration_test tool
cd dependencies/markstream
dart analyze --fatal-infos
cd ../..
```

- **Routine changes** — run `flutter test` with the affected files or directories and
  tests for their callers. For schema changes, include `test/core/database/app_database_schema_test.dart`
  and `test/core/database/schema_migrations_test.dart`. Run affected Markstream tests from
  `dependencies/markstream/` because the app suite does not cover that package.
- **Major integrations** — run the full `flutter test` suite in the root and again in
  `dependencies/markstream/`. PRs to `master` also check formatting, regenerated l10n
  output, translation freshness and the Python tests for localization and AppImage packaging.
- **Windows** — run separate Flutter builds and test invocations sequentially in
  a shared checkout to avoid contention over native libraries. When comparing
  failures, use the same environment and match test paths, full names and failure
  details against the base commit. Report skips separately.
- **Performance** — `test/perf/*_bench.dart` reports timings outside default test discovery.
  Run a benchmark explicitly, e.g. `flutter test test/perf/timeline_scroll_bench.dart`.
  Use assertion-based tests for regressions.
- Review `git status --short` and `git diff --check`. Keep build output and unrelated
  changes out of the patch. Required checks must pass. Report failures and skipped checks.

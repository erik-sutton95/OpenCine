# Localisation

Roadmap item S13-001 (issue #475): the apps follow the system language or one the operator picks,
from System Default and the languages each app ships. Strings are written in English and kept in
one place per module, so translators work on catalogs and resource files, never on code.

## Where strings live

| Platform | Module strings | Lookup |
| --- | --- | --- |
| Swift | `Sources/<Module>/Resources/Localizable.xcstrings` (String Catalog, `.process`ed in `Package.swift`; the package's `defaultLocalization` is `en`) | `String(localized: "…", bundle: .module)`, `Text("…", bundle: .module)` |
| Android | `Android/<module>/src/main/res/values/strings.xml`; a translation is `values-<qualifier>/strings.xml` with the same names | `stringResource(R.string.…)` in a composable, `context.getString` elsewhere |

A package module must name `bundle: .module`: a SwiftUI literal without it (`Text("Close")`,
`.accessibilityLabel("Close")`) is looked up in the app's main bundle and never finds the module's
translation. Android resource names in a shared module start with the module's prefix
(`monitor_` in `monitor-ui`) so they never collide with an app's.

Each module with a catalog has an internal `localized("…")` helper (`Localization.swift`) for the
places that take a `String`: labels passed to shared views, accessibility names, defaults. The
compiler extracts a literal passed to it like one passed to `Text`. A title that code also compares
or turns into an identifier keeps its English value, and only the words drawn for it are looked up
(`MonitorMediaFilterForm.heading(_:)`).

Interpolated Swift keys carry typed format specifiers (`"Step %lld of %lld"`, `"Connect %@"`);
an Android string with arguments numbers them (`%1$d`, `%2$s`). Text that names a camera value
(ISO 800, 1/50, N-Log) is data, not copy, and stays out of the catalogs.

## Keeping the catalogs in step

`scripts/sync-string-catalogs.sh` builds each module that has a catalog for the iOS Simulator,
reads the keys the compiler extracted (`.stringsdata`) and merges them into the catalog with
`xcstringstool sync`: new keys are added, keys no source uses any more are marked stale, and
translations are kept. Commit the catalogs it changes.

```sh
scripts/sync-string-catalogs.sh                 # every module with a catalog
scripts/sync-string-catalogs.sh MonitorUI       # one module
scripts/sync-string-catalogs.sh --check --no-build --derived-data <dd>   # CI: fail on a missing key
```

CI runs the check after its iOS Simulator build of the package. Android lint reports a string
that is missing from a translation, and the compiler a name that is missing from `values/`.

## The language picker

- `AppLanguageCatalog` (Swift `MonitorPresentation`, Kotlin `com.opencapture.monitorui.language`)
  lists the 21 roadmap languages with BCP 47 tags, endonyms and the right-to-left flag (Arabic,
  Urdu). `AppLanguageOptions.options(shipped:)` gives System Default first, then each language the
  app ships, in catalog order; a tag outside the catalog is left out.
- `MonitorLanguageSettings` (SwiftUI and Compose) draws them as a Language card; the shared
  settings screen shows it first on the System tab when the app passes a
  `MonitorSettingsLanguageSource` (`withLanguage(_:)` on iOS, `language =` on Android).
- `AppLanguageStore` keeps the choice:
  - iOS (`OpenCineAppKit`): the `AppleLanguages` list in the app's own defaults, the entry iOS
    Settings writes for a per-app language. The interface changes the next time the app opens.
  - Android (`appkit`): from Android 13 the system per-app language (`LocaleManager`), applied at
    once and shown in Android Settings; before 13 the app's preferences, applied by
    `AppLanguageStore.wrap` in each activity's `attachBaseContext`.
- An app ships a language by adding its localization (iOS: the Xcode project's known regions and
  the catalogs' translations; Android: `values-<qualifier>` folders and its locale config) and
  passing its tag to the store. The picker never offers a language the app does not ship.

Right-to-left layout for Arabic and Urdu is not done yet; see #475.

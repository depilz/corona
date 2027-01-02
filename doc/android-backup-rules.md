# Android backup rules

`build.settings` can declare what Android copies into the user's cloud backup and what it copies to a new device in a
device-to-device transfer. Without the key, the app keeps Android's defaults and its manifest is the same as before.

```lua
settings =
{
	android =
	{
		backupRules =
		{
			cloudBackup = false,
			deviceTransfer =
			{
				include = { { domain = "file", path = "saves" } },
				exclude = { { domain = "file", path = "saves/cache" } },
			},
		},
	},
}
```

## Rules

`backupRules` takes two rules, both optional:

- `cloudBackup`: what goes into the cloud backup;
- `deviceTransfer`: what moves to a new device in a device-to-device transfer.

A rule is one of:

- `false`: nothing. Every domain is excluded.
- `{ include = {...}, exclude = {...} }`: both lists optional. Each entry is `{ domain = "<domain>", path = "<path>" }`.
  With no `include`, everything is included except the excludes. With includes, only they are, less the excludes.
- absent: Android's default for that mode.

`domain` is one of Android's nine: `root`, `file`, `database`, `sharedpref`, `external`, `device_root`, `device_file`,
`device_database` and `device_sharedpref`. `path` is relative to the domain's folder; `.` is the whole domain. Corona's
Documents and Application Support folders are `app_data` and `app_support` in the `root` domain.

The build fails, naming the setting at fault, on an unknown key, an unknown domain, a path that holds `..`, or a value
of the wrong type.

## What the build writes

With the key set, the build writes two rule files and points the `<application>` element at them:

- `res/xml/corona_data_extraction_rules.xml`, as `android:dataExtractionRules`, read by Android 12 (API 31) and newer.
  It has a `<cloud-backup>` section and a `<device-transfer>` section, each only when its rule is given.
- `res/xml/corona_backup_rules.xml`, as `android:fullBackupContent`, read by Android 11 (API 30) and older.

A later build without the key removes both files and the two attributes.

### Android 11 and older

Android 11 and older read one set of rules for both modes. When only one rule is given, the old file holds that rule.
When both are given, it holds the stricter of the two:

- nothing, if either rule is `false`;
- otherwise the includes listed in both rules, with the same domain and path, and the excludes of both rules. A rule
  without includes counts as everything, so the other rule's includes are used. When both rules have includes and
  none is in both, nothing is backed up.

So an app with different rules for the two modes backs up less on these versions than on newer ones, never more.

## Libraries' own rules

With the key set, the manifest's `tools:replace` lists the two attributes, so these rules replace any that a library's
manifest declares. Those library rules are dropped without a warning. Before setting the key, check whether a library
in the app ships backup rules of its own, and copy into `backupRules` any exclusion it needs.

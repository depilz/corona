# Secure store

Three functions in `system` keep small secrets, such as an app's credentials, in the platform's secure store, and out
of the app's files.

```lua
local ok, message = system.setSecureItem( name, value [, options] )
local value, message = system.getSecureItem( name )
local ok, message = system.deleteSecureItem( name )
```

## Calls and results

`system.setSecureItem( name, value [, options] )` stores `value` under `name`, replacing any value there. It returns
`true`, or `false` and a message.

`system.getSecureItem( name )` returns:

- the stored string, when there is one;
- `nil` alone, when there is none;
- `nil` and a message, when the item could not be read.

`system.deleteSecureItem( name )` returns `true`, also when there was no such item, or `false` and a message.

Where the platform has no secure store, every call returns the message exactly `"unsupported"`. No other failure uses
that message, so a caller can tell four results apart: a value, none, a failed read and no store. A failed read is not
"none": the item may still be there, and a later read may succeed.

`options` is a table:

- `movesToNewDevice` (boolean, default `false`): on iOS, lets the item move to a new device with the user's data (see
  below). Other platforms ignore it.

## Names and values

- `name` is 1 to 128 characters, each a letter `A-Z` or `a-z`, a digit, `.`, `_` or `-`.
- `value` is any string of at most 64 KiB (65,536 bytes). Any bytes survive, NUL and the empty string included.

Any other name, or a longer value, returns `false, "invalid name"` or `false, "value too large"` (`nil, "invalid
name"` from `getSecureItem`) and changes nothing. These checks come first, so they give the same result on every
platform.

An argument of the wrong type raises an error, as elsewhere in `system`: a name or value that is not a string, an
`options` that is neither a table nor `nil`, or a `movesToNewDevice` that is not a boolean.

No value is ever written to a log, by these functions or by the platform code behind them.

## Platforms

| Platform | Store |
|---|---|
| iOS | Keychain |
| Android 6.0 (API 23) and newer | files encrypted under an Android Keystore key |
| Android below API 23 | none: `"unsupported"` |
| macOS, the Simulator, tvOS, Windows, Linux, HTML5 | none: `"unsupported"` |

### iOS

Each item is a generic password in the Keychain: the service is `<bundle id>.securestore` and the account is the
item's name. Items never sync through iCloud Keychain.

- By default an item is readable once the device has been unlocked after it started, and stays on this device: a
  backup restored to another device does not carry it.
- With `movesToNewDevice = true`, it is readable after the first unlock too, and the Keychain treats it as data that may
  move to a new device with an encrypted backup. Apple does not document whether a direct device-to-device transfer
  carries it. Apple documents that keychain items in an iCloud backup are restored only to the same device.
- Setting an item that exists updates it, including whether it may move.
- An item that is not there is "none". Any other Keychain error is a failed read or a failed write, and its message
  holds the error's status number. A read before the first unlock after the device started is such a failure.

### Android

Each item is a file in the app's no-backup folder (`getNoBackupFilesDir()/securestore/`), encrypted with AES-256-GCM
under a key kept in the Android Keystore. The item's name is bound to its contents, so a file renamed to another item
fails to read. The key needs no user authentication.

- A file is written to a temporary file, synced, and then renamed, so an interrupted write leaves the old value.
- A missing file is "none". A missing or unusable key, or a file that fails to decrypt, is a failed read; the next
  `setSecureItem` creates a missing key again.
- Android reports some errors that pass, such as busy security hardware, in the same way as a broken key. So
  `setSecureItem` tries once more, and if that fails too while other items are stored, it returns `false` and a message
  and changes nothing: a new key would lose those items. It makes a new key when there is no other item, or when
  Android says that the key is permanently invalidated. If the save then fails, the old value of that item can be lost.
  If the error never passes, delete the other items and set the item again.
- Nothing here leaves the device: the folder is outside every backup and transfer, and the key cannot leave the
  Keystore. `movesToNewDevice` is ignored.
- Calls are synchronous and run one at a time.

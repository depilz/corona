# Android: Google Cloud Messaging registration removed

Google Cloud Messaging is Google's push service from before Firebase. Since build 3665 the engine has sent no
registration request to Google. The code that prepared those requests is removed, together with its setting in
`config.lua`: `application.notification.google.projectNumber`.

New apps use the `plugin.notifications.v2` plugin for push notifications.

## What was removed

- The setting `projectNumber`. Nothing reads it any more.
- `register` and `unregister` of the Java class `com.ansca.corona.notifications.GoogleCloudMessagingServices`.

## What an app may notice

- An app that keeps the setting no longer gets its saved push address again at each start. The `notification` event of
  type `remoteRegistration` comes once, when the address arrives while the app runs.
- In such an app the project number is no longer saved beside a new address, so `getRegisteredProjectNumbers` and
  `getCommaSeparatedRegisteredProjectNumbers` give nothing for it.
- Native code that calls `register` or `unregister` stops compiling, or fails at the call if it was built before.
- The macOS and Windows Simulators print a "deprecated key" warning when `config.lua` sets `projectNumber` as text. The
  setting can be deleted.

## What still works

- `GoogleCloudMessagingBroadcastReceiver`: an app that names it in its `AndroidManifest.xml` can leave it there. A push
  that reaches it still shows its notification.
- The `remoteRegistration` event for a new push address, and saving that address.
- The class's five getters: `isRegistered`, `isUnregistered`, `getRegistrationId` and the two for project numbers.
- Firebase, which does not use this code.

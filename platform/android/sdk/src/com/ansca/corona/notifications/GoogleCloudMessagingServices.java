//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md 
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona.notifications;


/**
 * Processes the intents received from the Google Cloud Messaging service.
 * <p>
 * Also provides registration information after successfully registering for push notifications with Google.
 */
public final class GoogleCloudMessagingServices extends com.ansca.corona.ApplicationContextProvider {
	/** The name of the shared preferences used by this class to store settings. */
	private static final String CORONA_PREFERENCES_NAME = "Corona";

	/** The unique string key used to store the registration ID in the preferences file. */
	private static final String CORONA_PREFERENCE_REGISTRATION_ID_KEY = "google-cloud-messaging-registration-id";

	/** The unique string key used to store the registration ID in the preferences file. */
	private static final String CORONA_PREFERENCE_PROJECT_NUMBERS_KEY = "google-cloud-messaging-project-numbers";

	/** The unique name of the Intent extra data that stores the registration ID assigned to this application. */
	private static final String INTENT_EXTRA_REGISTRATION_ID = "registration_id";

	/** The unique name of the Intent extra data that stores a string indicating that this app was unregistered. */
	private static final String INTENT_EXTRA_UNREGISTERED = "unregistered";

	/** The unique name of the Intent extra data that stores an error string ID. */
	private static final String INTENT_EXTRA_ERROR_ID = "error";

	/** The unique name of the Intent extra data that stores a string indicating the type of message that was received. */
	private static final String INTENT_EXTRA_MESSAGE_TYPE = "message_type";

	/** The unique name of the Intent extra data that stores the number of messages deleted. */
	private static final String INTENT_EXTRA_TOTAL_DELETED = "total_deleted";

	/**
	 * The unique string ID assigned to this application after registering with the Google Cloud Messaging system.
	 * <p>
	 * Set to an empty string if this application is not registered.
	 */
	private static String sRegistrationId = null;

	/**
	 * String storing a comma separated list of project numbers that this application has been registered with.
	 * <p>
	 * Set to an empty string if this application is not registered.
	 */
	private static String sRegisteredProjectNumbers = null;

	/**
	 * Creates an interface to the Google Cloud Messaging system.
	 * @param context Reference to an Android created context needed to access Google's system.
	 *                <p>
	 *                Setting this to null will cause an exception to be thrown.
	 */
	public GoogleCloudMessagingServices(android.content.Context context) {
		super(context);

		// Fetch this application's registration information from its preferences file, if not done already.
		synchronized (GoogleCloudMessagingServices.class) {
			if (sRegistrationId == null) {
				sRegistrationId = "";
				sRegisteredProjectNumbers = "";
				try {
					String stringBuffer;
					android.content.SharedPreferences preferencesReader;
					preferencesReader = getApplicationContext().getSharedPreferences(
							CORONA_PREFERENCES_NAME, android.content.Context.MODE_PRIVATE);
					stringBuffer = preferencesReader.getString(CORONA_PREFERENCE_REGISTRATION_ID_KEY, "");
					if (stringBuffer != null) {
						sRegistrationId = stringBuffer;
					}
					stringBuffer = preferencesReader.getString(CORONA_PREFERENCE_PROJECT_NUMBERS_KEY, "");
					if (stringBuffer != null) {
						sRegisteredProjectNumbers = stringBuffer;
					}
				}
				catch (Exception ex) {
					ex.printStackTrace();
				}
			}
		}
	}

	/**
	 * Determines if this application is currently registered for push notifications from Google.
	 * @return Returns true if this application is currently registered. Returns false if not.
	 */
	public boolean isRegistered() {
		return (sRegistrationId.length() > 0);
	}

	/**
	 * Determines if this application is not currently registered for push notifications from Google.
	 * @return Returns true if this application is not registered. Returns false if it is.
	 */
	public boolean isUnregistered() {
		return !isRegistered();
	}

	/**
	 * Gets the unique string ID assigned to this application if currently registered for push notifications.
	 * @return Returns a unique string ID assigned to this application. This ID is needed to send notifications.
	 *         <p>
	 *         Returns an empty string if this application is not registered for push notifications.
	 */
	public String getRegistrationId() {
		return sRegistrationId;
	}

	/**
	 * Gets the project numbers this application used during registration as a comma separated string.
	 * @return Returns a string containing a list of comma seprated project numbers.
	 *         <p>
	 *         Returns an empty string if this application is not registered for push notifications.
	 */
	public String getCommaSeparatedRegisteredProjectNumbers() {
		synchronized (GoogleCloudMessagingServices.class) {
			if (sRegisteredProjectNumbers == null) {
				return "";
			}
			return sRegisteredProjectNumbers;
		}
	}

	/**
	 * Gets the project numbers this application used during registration.
	 * @return Returns an array of project number strings.
	 *         <p>
	 *         Returns null if this application is not registered for push notifications.
	 */
	public String[] getRegisteredProjectNumbers() {
		synchronized (GoogleCloudMessagingServices.class) {
			if ((sRegisteredProjectNumbers == null) || (sRegisteredProjectNumbers.length() <= 0)) {
				return null;
			}
			return sRegisteredProjectNumbers.split(",");
		}
	}

	/**
	 * Stores the given registration information.
	 * <p>
	 * This is a private method that stores the given information to static member variables and also saves
	 * them to this application's preferences file to be loaded when the application restarts.
	 * @param registrationId Unique string ID received from Google after successful registration.
	 *                       <p>
	 *                       Set to null or empty string to indicate this application has been unregistered.
	 * @param projectNumbers A string providing a comma separated list of unique project numbers that this
	 *                       application was registered under.
	 *                       <p>
	 *                       Set to null or empty string to indicate this application has been unregistered.
	 */
	private void saveRegistrationInformation(String registrationId, String projectNumbers) {
		synchronized (GoogleCloudMessagingServices.class) {
			// Do not allow the given settings to be null.
			if (registrationId == null) {
				registrationId = "";
			}
			if (projectNumbers == null) {
				projectNumbers = "";
			}

			// Update member variables.
			sRegistrationId = registrationId;
			sRegisteredProjectNumbers = projectNumbers;

			// Save the given values to this application's preferences file.
			try {
				android.content.SharedPreferences preferencesReader;
				preferencesReader = getApplicationContext().getSharedPreferences(
						CORONA_PREFERENCES_NAME, android.content.Context.MODE_PRIVATE);
				android.content.SharedPreferences.Editor preferencesWriter = preferencesReader.edit();
				preferencesWriter.putString(CORONA_PREFERENCE_REGISTRATION_ID_KEY, registrationId);
				preferencesWriter.putString(CORONA_PREFERENCE_PROJECT_NUMBERS_KEY, projectNumbers);
				preferencesWriter.commit();
			}
			catch (Exception ex) {
				ex.printStackTrace();
			}
		}
	}

	/**
	 * Processes an intent received from the Google Cloud Messaging system.
	 * <p>
	 * Will finalize registration, unregistration, or post a notification depending on the
	 * information provided by the given intent.
	 * <p>
	 * This is an internal method that is only expected to be called by the
	 * GoogleCloudMessagingBroadcastReceiver class when it receives notifications.
	 * @param intent The intent object received from Google Cloud Messaging.
	 */
	void process(android.content.Intent intent) {
		// Validate.
		if (intent == null) {
			return;
		}

		// Fetch the intent's action string.
		String actionName = intent.getAction();
		if ((actionName == null) || (actionName.length() <= 0)) {
			return;
		}

		// Handle the received message.
		if (actionName.equals("com.google.android.c2dm.intent.REGISTRATION")) {
			// This application has been successfully registered for push notifications.
			String registrationId = intent.getStringExtra(INTENT_EXTRA_REGISTRATION_ID);
			String unregisteredMessage = intent.getStringExtra(INTENT_EXTRA_UNREGISTERED);
			String errorId = intent.getStringExtra(INTENT_EXTRA_ERROR_ID);
			if ((registrationId != null) && (registrationId.length() > 0)) {
				// This application has been successfully registered for push notifications.
				onRegisteredWith(registrationId, "");
			}
			else if (unregisteredMessage != null) {
				// This application has been unregistered and will no longer receive push notifications.
				onUnregistered();
			}
			else if ((errorId != null) && (errorId.length() > 0)) {
				// An error response has been received.
				android.util.Log.i("Corona", "ERROR: Google Cloud Messaging Registration Error: " + errorId);
			}
		}
		else if (actionName.equals("com.google.android.c2dm.intent.RECEIVE")) {
			// A notification has been received.
			String messageTypeName = intent.getStringExtra(INTENT_EXTRA_MESSAGE_TYPE);
			if ((messageTypeName != null) && (messageTypeName.length() > 0)) {
				// A special message from Google's server has been received.
				if (messageTypeName.equals("deleted_messages")) {
					// Notifications have been deleted from the server.
					android.util.Log.v("Corona", "Google Cloud Messaging has deleted messages.");
				}
				else {
					// An unknown message was received. Log it.
					android.util.Log.v("Corona", "Received unkown message type '" +
								messageTypeName + "' from Google Cloud Messaging.");
				}
			}
			else {
				// A push notification has been received.
				onReceivedNotification(intent.getExtras());
			}
		}
	}

	/**
	 * Called when this application has been successfully registered for push notifications with Google.
	 * <p>
	 * Stores the given registration information and raises a "remoteRegistration" event in the Corona runtime.
	 * @param registrationId Unique string ID assigned to this application by Google. Cannot be null or empty.
	 * @param projectNumbers A string containing a comma separated list of project numbers this application
	 *                       has been registered under.
	 */
	private void onRegisteredWith(String registrationId, String projectNumbers) {
		// Validate.
		if ((registrationId == null) || (registrationId.length() <= 0)) {
			return;
		}

		// Store the given registration information.
		saveRegistrationInformation(registrationId, projectNumbers);

		// Queue the registration event to be sent to the Corona runtime, but only if it is currently running.
		com.ansca.corona.events.NotificationRegistrationTask event = new com.ansca.corona.events.NotificationRegistrationTask(registrationId);
		for (com.ansca.corona.CoronaRuntime runtime : com.ansca.corona.CoronaRuntimeProvider.getAllCoronaRuntimes()) {
			runtime.getTaskDispatcher().send(event);
		}
	}

	/**
	 * Called when this application has been successfully unregistered from Google's push notification system.
	 * <p>
	 * Clears the application's saved registration information.
	 */
	private void onUnregistered() {
		saveRegistrationInformation("", "");
	}

	/**
	 * Called when a notification has been received.
	 * <p>
	 * Posts a notification to the status bar using the settings from the given bundle.
	 * @param bundle Bundle expected to come from a "com.google.android.c2dm.intent.RECEIVE" intent.
	 */
	private void onReceivedNotification(android.os.Bundle bundle) {
		// Validate.
		if (bundle == null) {
			return;
		}

		// Set up a new status bar notification.
		NotificationServices notificationServices = new NotificationServices(getApplicationContext());
		StatusBarNotificationSettings settings = new StatusBarNotificationSettings();
		settings.setId(notificationServices.reserveId());
		settings.setSourceName("google");
		settings.setSourceLocal(false);
		settings.setSourceDataName("androidGcmBundle");
		settings.setSourceData(com.ansca.corona.CoronaData.from(bundle));

		// Set the title to the application name by default.
		String applicationName = com.ansca.corona.CoronaEnvironment.getApplicationName();
		settings.setContentTitle(applicationName);
		settings.setTickerText(applicationName);

		// Copy the alert information from the bundle.
		Object value = bundle.get("alert");
		if (value instanceof String) {
			// If the alert string is a JSON table, then fetch its fields.
			String alertString = (String)value;
			boolean isJson = false;
			try {
				org.json.JSONObject jsonObject = new org.json.JSONObject(alertString);
				value = jsonObject.opt("title");
				if (value instanceof String) {
					settings.setContentTitle((String)value);
				}
				value = jsonObject.opt("body");
				if (value instanceof String) {
					settings.setContentText((String)value);
					settings.setTickerText((String)value);
				}
				else {
					value = jsonObject.opt("text");
					if (value instanceof String) {
						settings.setContentText((String)value);
						settings.setTickerText((String)value);
					}
				}
				value = jsonObject.opt("number");
				if (value instanceof Number) {
					settings.setBadgeNumber(((Number)value).intValue());
				}
				isJson = true;
			}
			catch (Exception ex) { }

			// If the alert string is not JSON, then accept the string as is.
			if (isJson == false) {
				settings.setContentText(alertString);
				settings.setTickerText(alertString);
			}
		}
		else if (value == null) {
			// If an alert field was not provided, then check the bundle itself.
			// Note: This is how Fuse provides notifications.
			value = bundle.get("title");
			if (value instanceof String) {
				settings.setContentTitle((String)value);
			}
			value = bundle.get("body");
			if (value instanceof String) {
				settings.setContentText((String)value);
				settings.setTickerText((String)value);
			}
			else {
				value = bundle.get("text");
				if (value instanceof String) {
					settings.setContentText((String)value);
					settings.setTickerText((String)value);
				}
			}
			value = bundle.get("number");
			if (value instanceof Number) {
				settings.setBadgeNumber(((Number)value).intValue());
			}
		}

		// Set the path to a custom sound file, if provided.
		value = bundle.get("sound");
		if (value instanceof String) {
			android.net.Uri uri = null;
			try {
				uri = com.ansca.corona.storage.FileContentProvider.createContentUriForFile(
							getApplicationContext(), ((String)value).trim());
			}
			catch (Exception ex) {
				ex.printStackTrace();
			}
			settings.setSoundFileUri(uri);
		}

		// Copy the bundle's custom data, if provided.
		com.ansca.corona.CoronaData.Table customData = null;
		value = bundle.get("custom");
		if (value instanceof String) {
			try {
				customData = com.ansca.corona.CoronaData.Table.from(new org.json.JSONObject((String)value));
			}
			catch (Exception ex) { }
		}
		else if (value instanceof android.os.Bundle) {
			customData = com.ansca.corona.CoronaData.Table.from((android.os.Bundle)value);
		}
		if (customData != null) {
			settings.setData(customData);
		}

		// Post the notification to the status bar.
		notificationServices.post(settings);
	}
}

//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Corona game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@coronalabs.com
//
//////////////////////////////////////////////////////////////////////////////

package com.ansca.corona.storage;

import android.content.Context;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import java.io.DataInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.InvalidKeyException;
import java.security.KeyStore;
import java.security.UnrecoverableKeyException;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/**
 * Keeps the secure items of system.setSecureItem(), system.getSecureItem() and system.deleteSecureItem().
 * <p>
 * Each item is one file in the app's no-backup folder, encrypted with AES-256-GCM under one Android Keystore key
 * that needs no user authentication. The file holds the 12-byte IV followed by the ciphertext, and the item's name
 * is bound as associated data. A missing file is "no item". A missing or unusable key, or a file that fails to
 * decrypt, is a failed read; the next set creates the key again. Nothing here ever leaves the device.
 * <p>
 * Requires API Level 23: callers check the API Level before touching this class. Calls are synchronous and
 * serialised. Error messages never contain a value.
 */
@android.annotation.TargetApi(23)
public final class SecureStore {
	private static final String KEY_STORE = "AndroidKeyStore";
	private static final String KEY_ALIAS = "com.ansca.corona.securestore";
	private static final String TRANSFORMATION = "AES/GCM/NoPadding";
	private static final int IV_LENGTH = 12;
	private static final int TAG_LENGTH = 16;
	private static final int MAX_FILE_LENGTH = IV_LENGTH + 64 * 1024 + TAG_LENGTH;
	private static final String FOLDER_NAME = "securestore";
	// Names may be "." or "..", so a file name never is the bare name.
	private static final String ITEM_SUFFIX = ".item";
	private static final String TEMPORARY_SUFFIX = ".tmp";

	/** Constructor made private to prevent instances from being made. */
	private SecureStore() {}

	/**
	 * Stores the given bytes under the given name, replacing any earlier value.
	 * @return Returns null on success, or an error message.
	 */
	public static synchronized String set(Context context, String name, byte[] value) {
		try {
			File folder = folderFor(context);
			if (!folder.isDirectory() && !folder.mkdirs()) {
				return "could not save: the folder could not be created";
			}
			Cipher cipher = Cipher.getInstance(TRANSFORMATION);
			initForEncryption(cipher);
			cipher.updateAAD(name.getBytes(StandardCharsets.UTF_8));
			byte[] ciphertext = cipher.doFinal(value);
			byte[] iv = cipher.getIV();
			if (iv == null || iv.length != IV_LENGTH) {
				return "could not save: unexpected IV length";
			}
			writeAtomically(itemFile(folder, name), iv, ciphertext);
			return null;
		}
		catch (Exception ex) {
			return "could not save: " + ex.toString();
		}
	}

	/**
	 * Reads the item of the given name.
	 * @return Returns the item's bytes, null when there is no such item, or a String holding an error message.
	 */
	public static synchronized Object get(Context context, String name) {
		try {
			File file = itemFile(folderFor(context), name);
			if (!file.exists()) {
				return null;
			}
			long length = file.length();
			if (length < IV_LENGTH + TAG_LENGTH || length > MAX_FILE_LENGTH) {
				return "could not read: the item is damaged";
			}
			byte[] data = readAll(file);
			SecretKey key = (SecretKey)loadKeyStore().getKey(KEY_ALIAS, null);
			if (key == null) {
				return "could not read: the key is missing";
			}
			Cipher cipher = Cipher.getInstance(TRANSFORMATION);
			cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(TAG_LENGTH * 8, data, 0, IV_LENGTH));
			cipher.updateAAD(name.getBytes(StandardCharsets.UTF_8));
			return cipher.doFinal(data, IV_LENGTH, data.length - IV_LENGTH);
		}
		catch (Exception ex) {
			return "could not read: " + ex.toString();
		}
	}

	/**
	 * Deletes the item of the given name. Succeeds also when there is no such item.
	 * @return Returns null on success, or an error message.
	 */
	public static synchronized String delete(Context context, String name) {
		try {
			File file = itemFile(folderFor(context), name);
			if (file.delete() || !file.exists()) {
				return null;
			}
			return "could not delete the item";
		}
		catch (Exception ex) {
			return "could not delete: " + ex.toString();
		}
	}

	private static File folderFor(Context context) {
		return new File(context.getNoBackupFilesDir(), FOLDER_NAME);
	}

	private static File itemFile(File folder, String name) {
		return new File(folder, name + ITEM_SUFFIX);
	}

	private static KeyStore loadKeyStore() throws GeneralSecurityException, IOException {
		KeyStore keyStore = KeyStore.getInstance(KEY_STORE);
		keyStore.load(null);
		return keyStore;
	}

	/** Uses the existing key; creates it when it is missing, and again when it can no longer be used. */
	private static void initForEncryption(Cipher cipher) throws GeneralSecurityException, IOException {
		KeyStore keyStore = loadKeyStore();
		try {
			SecretKey key = (SecretKey)keyStore.getKey(KEY_ALIAS, null);
			if (key != null) {
				cipher.init(Cipher.ENCRYPT_MODE, key);
				return;
			}
		}
		catch (InvalidKeyException | UnrecoverableKeyException ex) {
			keyStore.deleteEntry(KEY_ALIAS);
		}
		cipher.init(Cipher.ENCRYPT_MODE, createKey());
	}

	private static SecretKey createKey() throws GeneralSecurityException {
		KeyGenParameterSpec spec = new KeyGenParameterSpec.Builder(
					KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
				.setBlockModes(KeyProperties.BLOCK_MODE_GCM)
				.setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
				.setKeySize(256)
				.build();
		KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEY_STORE);
		generator.init(spec);
		return generator.generateKey();
	}

	/** Writes a temporary file, syncs it to storage, then renames it over the item's file. */
	private static void writeAtomically(File file, byte[] iv, byte[] ciphertext) throws IOException {
		File temporaryFile = new File(file.getPath() + TEMPORARY_SUFFIX);
		try (FileOutputStream stream = new FileOutputStream(temporaryFile)) {
			stream.write(iv);
			stream.write(ciphertext);
			stream.getFD().sync();
		}
		if (!temporaryFile.renameTo(file)) {
			temporaryFile.delete();
			throw new IOException("the temporary file could not be renamed");
		}
	}

	private static byte[] readAll(File file) throws IOException {
		try (DataInputStream stream = new DataInputStream(new FileInputStream(file))) {
			byte[] data = new byte[(int)file.length()];
			stream.readFully(data);
			return data;
		}
	}
}

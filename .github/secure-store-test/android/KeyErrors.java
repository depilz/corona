package com.example.securestorekeys;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.Context;
import android.os.Bundle;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import com.ansca.corona.storage.SecureStore;
import java.io.File;
import java.io.InputStream;
import java.io.OutputStream;
import java.security.Key;
import java.security.KeyStore;
import java.security.KeyStoreException;
import java.security.KeyStoreSpi;
import java.security.Provider;
import java.security.Security;
import java.security.UnrecoverableKeyException;
import java.security.cert.Certificate;
import java.util.Arrays;
import java.util.Date;
import java.util.Enumeration;
import javax.crypto.KeyGenerator;

/**
 * SecureStore when the Android Keystore fails. Its KeyStore.getInstance("AndroidKeyStore") gets FaultyKeyStore, which
 * passes every call on to the real one and fails a given number of key reads; keys and ciphers are the device's own.
 */
public final class KeyErrors extends Instrumentation {
	private static final String ALIAS = "com.ansca.corona.securestore";
	private static final String UNUSABLE_ALIAS = "unusable";

	/** How a key read fails. */
	enum Fault {
		/** getKey() throws, as for any error that the Keystore does not expect. */
		UNRECOVERABLE,
		/** Cipher.init() throws the Keystore's own InvalidKeyException: the key that it gets is for another block mode. */
		INVALID,
		/** Cipher.init() throws the Keystore's own KeyPermanentlyInvalidatedException: its key is deleted after the read. */
		INVALIDATED
	}

	private static KeyStore sRealStore;
	private static Fault sFault;
	private static int sFaultsLeft;

	private final StringBuilder fReport = new StringBuilder();
	private int fFailures = 0;
	private String fCase;
	private Context fContext;
	private File fFolder;
	private Date fKeyDate;

	@Override
	public void onCreate(Bundle arguments) {
		super.onCreate(arguments);
		start();
	}

	@Override
	public void onStart() {
		try {
			fContext = getTargetContext();
			fFolder = new File(fContext.getNoBackupFilesDir(), "securestore");
			sRealStore = KeyStore.getInstance("AndroidKeyStore");
			sRealStore.load(null);
			Security.insertProviderAt(new FaultyProvider(), 1);
			runCases();
		}
		catch (Throwable ex) {
			check("no exception, got " + ex, false);
		}
		fReport.append("secure-store-keys: ").append(fFailures == 0 ? "PASS" : "FAIL");
		Bundle results = new Bundle();
		results.putString(REPORT_KEY_STREAMRESULT, fReport.append("\n").toString());
		finish(Activity.RESULT_OK, results);
	}

	private void runCases() throws Exception {
		for (Fault fault : new Fault[] { Fault.UNRECOVERABLE, Fault.INVALID }) {
			begin("one error, other items: " + fault, "token", "other");
			fail(fault, 1);
			checkSaved("token", "new");
			checkValue("other", "other");
			checkKeyStays();

			begin("two errors, other items: " + fault, "token", "other");
			fail(fault, 2);
			checkNotSaved("token", "new");
			checkValue("token", "token");
			checkValue("other", "other");
			checkKeyStays();
			checkSaved("token", "new");

			begin("two errors, nothing stored: " + fault);
			fail(fault, 2);
			checkSaved("token", "new");

			begin("two errors, only the item being saved is stored: " + fault, "token");
			check("leftover file", new File(fFolder, "other.item.tmp").createNewFile());
			fail(fault, 2);
			checkSaved("token", "new");

			begin("two errors, only the item being saved is stored, no new key can be made: " + fault, "token");
			fail(fault, 2);
			Provider realProvider = Security.getProvider("AndroidKeyStore");
			Security.removeProvider("AndroidKeyStore");
			checkNotSaved("token", "new");
			Security.addProvider(realProvider);
			checkValue("token", "token");
			checkKeyStays();
		}

		begin("invalidated for good, other items", "token", "other");
		fail(Fault.INVALIDATED, 2);
		checkSaved("token", "new");
		checkFailedRead("other");

		// The stored key itself is one that the Keystore refuses on every use.
		begin("broken for good, other items", "token", "other");
		byte[] other = read("other");
		makeUnusableKey(ALIAS);
		fKeyDate = sRealStore.getCreationDate(ALIAS);
		checkNotSaved("token", "new");
		checkNotSaved("token", "new");
		checkKeyStays();
		check("the file of the other item stays", Arrays.equals(other, read("other")));
		check("the other item can be deleted", SecureStore.delete(fContext, "other") == null);
		checkSaved("token", "new");

		begin("broken for good, only the item being saved is stored", "token");
		makeUnusableKey(ALIAS);
		checkSaved("token", "new");

		begin("restored on another device: no files, no key");
		checkSaved("token", "new");

		begin("the files without their key", "token", "other");
		sRealStore.deleteEntry(ALIAS);
		checkFailedRead("token");
		checkSaved("token", "new");
		checkFailedRead("other");

		begin("end");
	}

	/** Starts a case with a new key and the given items, each holding its own name. */
	private void begin(String name, String... items) throws Exception {
		fCase = name;
		sRealStore.deleteEntry(ALIAS);
		File[] files = fFolder.listFiles();
		for (File file : files == null ? new File[0] : files) {
			file.delete();
		}
		for (String item : items) {
			if (save(item, item) != null) {
				throw new IllegalStateException(item + " could not be saved");
			}
		}
		fKeyDate = sRealStore.getCreationDate(ALIAS);
	}

	/** Makes the next key reads fail, at most until the next save ends. */
	private static void fail(Fault fault, int times) throws Exception {
		makeUnusableKey(UNUSABLE_ALIAS);
		sFault = fault;
		sFaultsLeft = times;
	}

	private String save(String name, String value) throws Exception {
		String error = SecureStore.set(fContext, name, value.getBytes("UTF-8"));
		sFaultsLeft = 0;
		return error;
	}

	private void check(String what, boolean isTrue) {
		if (!isTrue) {
			fFailures++;
		}
		fReport.append(isTrue ? "ok    " : "FAIL  ").append(fCase).append(": ").append(what).append("\n");
	}

	private void checkSaved(String name, String value) throws Exception {
		String error = save(name, value);
		check(name + " is saved" + (error == null ? "" : ", got " + error), error == null);
		checkValue(name, value);
	}

	private void checkNotSaved(String name, String value) throws Exception {
		String error = save(name, value);
		check(name + " is not saved, got " + error, error != null);
	}

	private void checkValue(String name, String value) throws Exception {
		Object result = SecureStore.get(fContext, name);
		boolean isValue = result instanceof byte[] && Arrays.equals((byte[])result, value.getBytes("UTF-8"));
		check(name + " reads " + value + (isValue ? "" : ", got " + result), isValue);
	}

	/** A key that is made again under the same name has another date. */
	private void checkKeyStays() throws Exception {
		check("the key stays", fKeyDate.equals(sRealStore.getCreationDate(ALIAS)));
	}

	private void checkFailedRead(String name) {
		Object result = SecureStore.get(fContext, name);
		check(name + " is a failed read, got " + result, result instanceof String);
	}

	private byte[] read(String name) throws Exception {
		return java.nio.file.Files.readAllBytes(new File(fFolder, name + ".item").toPath());
	}

	private static void makeUnusableKey(String alias) throws Exception {
		KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
		generator.init(new KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT)
				.setBlockModes(KeyProperties.BLOCK_MODE_CBC)
				.setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_PKCS7)
				.build());
		generator.generateKey();
	}

	private static final class FaultyProvider extends Provider {
		FaultyProvider() {
			super("FaultyKeyStore", 1.0, "AndroidKeyStore with failing key reads");
			put("KeyStore.AndroidKeyStore", FaultyKeyStore.class.getName());
		}
	}

	/** The real store, except that engineGetKey fails while faults are left. */
	public static final class FaultyKeyStore extends KeyStoreSpi {
		private Key fInvalidatedKey;

		@Override
		public Key engineGetKey(String alias, char[] password) throws UnrecoverableKeyException {
			try {
				if (sFaultsLeft == 0) {
					return sRealStore.getKey(alias, password);
				}
				sFaultsLeft--;
				if (sFault == Fault.UNRECOVERABLE) {
					throw new UnrecoverableKeyException("Failed to obtain information about key");
				}
				if (sFault == Fault.INVALID) {
					return sRealStore.getKey(UNUSABLE_ALIAS, password);
				}
				if (fInvalidatedKey == null) {
					fInvalidatedKey = sRealStore.getKey(alias, password);
					sRealStore.deleteEntry(alias);
				}
				return fInvalidatedKey;
			}
			catch (UnrecoverableKeyException ex) {
				throw ex;
			}
			catch (Exception ex) {
				throw new IllegalStateException(ex);
			}
		}

		@Override
		public void engineDeleteEntry(String alias) throws KeyStoreException {
			sRealStore.deleteEntry(alias);
		}

		@Override public void engineLoad(InputStream stream, char[] password) {}
		@Override public Certificate[] engineGetCertificateChain(String alias) { return null; }
		@Override public Certificate engineGetCertificate(String alias) { return null; }
		@Override public Date engineGetCreationDate(String alias) { return null; }
		@Override public void engineSetKeyEntry(String alias, Key key, char[] password, Certificate[] chain) {}
		@Override public void engineSetKeyEntry(String alias, byte[] key, Certificate[] chain) {}
		@Override public void engineSetCertificateEntry(String alias, Certificate certificate) {}
		@Override public Enumeration<String> engineAliases() { return null; }
		@Override public boolean engineContainsAlias(String alias) { return false; }
		@Override public int engineSize() { return 0; }
		@Override public boolean engineIsKeyEntry(String alias) { return false; }
		@Override public boolean engineIsCertificateEntry(String alias) { return false; }
		@Override public String engineGetCertificateAlias(Certificate certificate) { return null; }
		@Override public void engineStore(OutputStream stream, char[] password) {}
	}
}

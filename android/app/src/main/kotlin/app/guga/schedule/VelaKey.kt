package app.guga.schedule

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.Signature
import java.util.Calendar
import javax.security.auth.x500.X500Principal

/** 只用于本机导出的咕嘎快应用。私钥留在 Android Keystore，不随 APK 分发。 */
internal object VelaKey {
    private const val ALIAS = "guga.wrist.vela.v1"

    @Synchronized
    fun request(data: ByteArray?): Any {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (!store.containsAlias(ALIAS)) {
            val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_RSA, "AndroidKeyStore")
            generator.initialize(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN)
                .setDigests(KeyProperties.DIGEST_SHA256)
                .setSignaturePaddings(KeyProperties.SIGNATURE_PADDING_RSA_PKCS1)
                .setKeySize(2048)
                .setCertificateSubject(X500Principal("CN=Guga Wrist"))
                .setCertificateNotAfter(Calendar.getInstance().apply { add(Calendar.YEAR, 25) }.time)
                .build())
            generator.generateKeyPair()
        }
        val entry = store.getEntry(ALIAS, null) as KeyStore.PrivateKeyEntry
        if (data == null) return listOf(entry.certificate.encoded, entry.certificate.publicKey.encoded)
        return Signature.getInstance("SHA256withRSA").run {
            initSign(entry.privateKey)
            update(data)
            sign()
        }
    }
}

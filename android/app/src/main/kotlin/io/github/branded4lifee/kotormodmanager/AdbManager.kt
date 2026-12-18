package io.github.branded4lifee.kotormodmanager

import android.content.Context
import android.os.Build
import io.github.muntashirakon.adb.AbsAdbConnectionManager
import org.bouncycastle.asn1.x500.X500Name
import org.bouncycastle.cert.jcajce.JcaX509CertificateConverter
import org.bouncycastle.cert.jcajce.JcaX509v3CertificateBuilder
import org.bouncycastle.operator.jcajce.JcaContentSignerBuilder
import java.io.File
import java.math.BigInteger
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.cert.Certificate
import java.security.cert.CertificateFactory
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Date

/**
 * The app's own Wireless debugging client.
 *
 * Wireless debugging trusts a client once it has paired with the 6-digit
 * code. The client is known by its key, which is made once and kept in the
 * app's private no-backup folder, so pairing survives restarts.
 */
class AdbManager private constructor(dir: File) : AbsAdbConnectionManager() {

    private val key: PrivateKey
    private val cert: Certificate

    init {
        setApi(Build.VERSION.SDK_INT)
        dir.mkdirs()
        val keyFile = File(dir, "key.pk8")
        val certFile = File(dir, "cert.der")
        if (keyFile.isFile && certFile.isFile) {
            key = KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(keyFile.readBytes()))
            cert = certFile.inputStream().use { CertificateFactory.getInstance("X.509").generateCertificate(it) }
        } else {
            val gen = KeyPairGenerator.getInstance("RSA")
            gen.initialize(2048, SecureRandom())
            val pair = gen.generateKeyPair()
            val now = System.currentTimeMillis()
            val name = X500Name("CN=KOTOR Mod Manager")
            val builder = JcaX509v3CertificateBuilder(
                name, BigInteger.valueOf(now), Date(now - DAY), Date(now + 3650L * DAY), name, pair.public,
            )
            val signer = JcaContentSignerBuilder("SHA256withRSA").build(pair.private)
            val made = JcaX509CertificateConverter().getCertificate(builder.build(signer))
            keyFile.writeBytes(pair.private.encoded)
            certFile.writeBytes(made.encoded)
            key = pair.private
            cert = made
        }
    }

    override fun getPrivateKey(): PrivateKey = key

    override fun getCertificate(): Certificate = cert

    override fun getDeviceName(): String = "KOTOR Mod Manager"

    companion object {
        private const val DAY = 86_400_000L

        @Volatile
        private var instance: AdbManager? = null

        fun get(context: Context): AdbManager =
            instance ?: synchronized(this) {
                instance ?: AdbManager(File(context.applicationContext.noBackupFilesDir, "adb")).also { instance = it }
            }
    }
}

package app.guga.watch

import app.guga.link.WatchLink
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.math.BigInteger
import java.security.GeneralSecurityException

class WatchLinkTest {
    private val phone = WatchLink.random(WatchLink.ID)
    private val hello = WatchLink.Hello(WatchLink.random(WatchLink.ID), WatchLink.random(WatchLink.NONCE), "OPPO Watch 2")

    private fun agree(a: String, b: String, seen: WatchLink.Hello = hello): Pair<WatchLink.Agreement, WatchLink.Agreement> {
        val p = WatchLink.Speke(a)
        val w = WatchLink.Speke(b)
        return p.agree(w.public, p.public, w.public, phone, seen) to w.agree(p.public, p.public, w.public, phone, hello)
    }

    @Test fun 素数没有抄错() {
        assertEquals(2048, WatchLink.Speke.P.bitLength())
        assertTrue(WatchLink.Speke.P.isProbablePrime(40))
        assertTrue(WatchLink.Speke.P.shiftRight(1).isProbablePrime(40))
    }

    @Test fun 数字对上才得到同一把密钥() {
        val (p, w) = agree("0427", "0427")
        assertArrayEquals(p.secret, w.secret)
        assertArrayEquals(p.phoneProof, w.phoneProof)
        assertFalse(p.phoneProof.contentEquals(p.watchProof))
        val (x, y) = agree("0427", "0428")
        assertFalse(x.watchProof.contentEquals(y.watchProof))
        // 同样的数字，每次换出来的密钥也不同。
        assertFalse(agree("0427", "0427").first.secret.contentEquals(p.secret))
    }

    @Test fun 中间换了手表身份就对不上() {
        val fake = WatchLink.Hello(WatchLink.random(WatchLink.ID), hello.nonce, "")
        val (p, w) = agree("0427", "0427", fake)
        assertFalse(p.watchProof.contentEquals(w.watchProof))
    }

    @Test fun 拒绝会泄露密钥的公开值() {
        val s = WatchLink.Speke("0427")
        fun fixed(n: BigInteger) = n.toByteArray().let { raw -> ByteArray(256 - minOf(raw.size, 256)) + raw.takeLast(256).toByteArray() }
        for (n in listOf(BigInteger.ZERO, BigInteger.ONE, WatchLink.Speke.P - BigInteger.ONE, WatchLink.Speke.P))
            assertThrows(IOException::class.java) { s.agree(fixed(n), s.public, fixed(n), phone, hello) }
        assertThrows(IOException::class.java) { s.agree(ByteArray(3), s.public, s.public, phone, hello) }
    }

    @Test fun 密文改一位换个用途换次连接都打不开() {
        val secret = WatchLink.random(32)
        val sealed = WatchLink.Session(secret, hello.nonce).seal(WatchLink.SCHEDULE, "课表".toByteArray())
        assertEquals("课表", String(WatchLink.Session(secret, hello.nonce).open(WatchLink.SCHEDULE, sealed)))
        assertThrows(GeneralSecurityException::class.java) { WatchLink.Session(secret, hello.nonce).open(WatchLink.PROOF, sealed) }
        assertThrows(GeneralSecurityException::class.java) { WatchLink.Session(secret, WatchLink.random(16)).open(WatchLink.SCHEDULE, sealed) }
        sealed[20] = (sealed[20] + 1).toByte()
        assertThrows(GeneralSecurityException::class.java) { WatchLink.Session(secret, hello.nonce).open(WatchLink.SCHEDULE, sealed) }
    }

    @Test fun 任意分段都能拼回来() {
        val body = WatchLink.random(5000)
        for (step in listOf(1, 3, 20, 509, 6000)) {
            val a = WatchLink.Assembler()
            var out: ByteArray? = null
            for (chunk in WatchLink.frame(body).toList().chunked(step)) {
                assertNull(out)
                out = a.add(chunk.toByteArray()) { WatchLink.LARGE }
            }
            assertArrayEquals(body, out)
        }
    }

    @Test fun 陌生手机发不进长内容() {
        val a = WatchLink.Assembler()
        assertThrows(IOException::class.java) {
            for (chunk in WatchLink.frame(ByteArray(5000)).toList().chunked(500)) a.add(chunk.toByteArray()) { WatchLink.SMALL }
        }
        assertThrows(IOException::class.java) { WatchLink.Assembler().add(ByteArray(4) { 127 }) { WatchLink.LARGE } }
        assertThrows(IOException::class.java) { WatchLink.Assembler().add(WatchLink.frame(ByteArray(3)) + 1) { WatchLink.LARGE } }
        assertThrows(IOException::class.java) { WatchLink.gunzip(WatchLink.gzip(ByteArray(9 shl 20))) }
    }

    @Test fun 广播只有配过对的手机认得() {
        val secret = WatchLink.random(32)
        val mark = WatchLink.beacon(true, secret)
        assertTrue(WatchLink.isMine(mark, secret) && WatchLink.isOpen(mark))
        assertFalse(WatchLink.isMine(mark, WatchLink.random(32)))
        assertFalse(WatchLink.isOpen(WatchLink.beacon(false, secret)))
        assertFalse(mark.contentEquals(WatchLink.beacon(true, secret)))
    }

    @Test fun 开头信息来回一致() {
        val back = WatchLink.Hello.parse(hello.bytes())
        assertArrayEquals(hello.watch, back.watch)
        assertArrayEquals(hello.nonce, back.nonce)
        assertEquals("OPPO Watch 2", back.name)
        assertThrows(IOException::class.java) { WatchLink.Hello.parse(byteArrayOf(9) + hello.bytes().drop(1)) }
    }

    /** iPhone 版用 Dart 另写了一份约定，这里解开它加密的课表；反方向由 test/watch_link_test.dart 核对。 */
    @Test fun 解得开iPhone送来的课表() {
        val v = org.json.JSONObject(java.io.File("../../test/fixtures/watch_link.json").readText())
        fun hex(key: String) = v.getString(key).chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        val session = WatchLink.Session(hex("secret"), WatchLink.Hello.parse(hex("hello")).nonce)
        val plain = String(WatchLink.gunzip(session.open(WatchLink.SCHEDULE, hex("schedule"))))
        assertEquals("""{"monday":"2026-09-07","name":"高等数学"}""", plain)
        assertTrue(WatchLink.isMine(hex("beacon"), hex("secret")))
    }
}

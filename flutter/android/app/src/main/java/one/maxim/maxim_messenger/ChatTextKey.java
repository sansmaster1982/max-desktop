package one.maxim.maxim_messenger;

import java.nio.ByteBuffer;
import java.nio.CharBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.PBEKeySpec;

/** Android API 26+ provider for the existing Dark Message v1 text format. */
final class ChatTextKey {
    private ChatTextKey() {}

    static byte[] derive(byte[] utf8, byte[] salt)
            throws GeneralSecurityException, CharacterCodingException {
        CharBuffer decoded = null;
        char[] chars = null;
        PBEKeySpec spec = null;
        try {
            if (salt.length != 16 || utf8.length == 0 || utf8.length > 4096) {
                throw new IllegalArgumentException();
            }
            decoded = StandardCharsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(utf8));
            chars = new char[decoded.remaining()];
            decoded.get(chars);
            spec = new PBEKeySpec(chars, salt, 600000, 256);
            return SecretKeyFactory.getInstance("PBKDF2WithHmacSHA512")
                    .generateSecret(spec).getEncoded();
        } finally {
            if (spec != null) spec.clearPassword();
            if (chars != null) Arrays.fill(chars, '\0');
            if (decoded != null && decoded.hasArray()) Arrays.fill(decoded.array(), '\0');
            Arrays.fill(utf8, (byte) 0);
        }
    }
}

package com.fingolan.app;

import android.util.Base64;

import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.ConnectException;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.charset.StandardCharsets;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/** 和 Mac 上 fingo-lan 服务说话的唯一通道：一行一个 JSON，HMAC-SHA256 挑战应答。 */
public final class LanClient {

    public static final int DEFAULT_PORT = 47123;
    private static final String ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";

    public static final class Result {
        public final boolean ok;
        public final String message;

        Result(boolean ok, String message) {
            this.ok = ok;
            this.message = message;
        }
    }

    private LanClient() {
    }

    /** Crockford Base32 解码：忽略横杠空格，I/L 当 1，O 当 0，U 当 V。 */
    public static byte[] decodeCode(String text) {
        int value = 0;
        int bits = 0;
        byte[] out = new byte[text.length()];
        int count = 0;
        for (char raw : text.toUpperCase().toCharArray()) {
            if (raw == '-' || raw == ' ') {
                continue;
            }
            char ch = raw;
            if (ch == 'I' || ch == 'L') {
                ch = '1';
            } else if (ch == 'O') {
                ch = '0';
            } else if (ch == 'U') {
                ch = 'V';
            }
            int index = ALPHABET.indexOf(ch);
            if (index < 0) {
                throw new IllegalArgumentException("bad character: " + raw);
            }
            value = (value << 5) | index;
            bits += 5;
            if (bits >= 8) {
                out[count++] = (byte) ((value >> (bits - 8)) & 0xFF);
                bits -= 8;
            }
        }
        byte[] trimmed = new byte[count];
        System.arraycopy(out, 0, trimmed, 0, count);
        return trimmed;
    }

    public static Result unlock(String host, int port, String code, int timeoutMs) {
        byte[] secret;
        try {
            secret = decodeCode(code);
        } catch (IllegalArgumentException e) {
            return new Result(false, "配对码里有不认识的字符");
        }
        if (secret.length != 10) {
            return new Result(false, "配对码长度不对，应该是 16 位（4 组 4 位）");
        }

        Socket socket = new Socket();
        try {
            socket.connect(new InetSocketAddress(host, port), timeoutMs);
            socket.setSoTimeout(timeoutMs);
            OutputStream out = socket.getOutputStream();
            BufferedReader in = new BufferedReader(
                    new InputStreamReader(socket.getInputStream(), StandardCharsets.UTF_8));

            out.write("{\"v\":1,\"t\":\"hello\"}\n".getBytes(StandardCharsets.UTF_8));
            out.flush();

            String challengeLine = in.readLine();
            if (challengeLine == null) {
                return new Result(false, "Mac 没回话就断开连接了");
            }
            JSONObject challenge = new JSONObject(challengeLine);
            String nonce = challenge.optString("nonce", "");
            String macId = challenge.optString("mac", "");
            if (nonce.isEmpty() || macId.isEmpty()) {
                return new Result(false, "握手失败：Mac 返回的数据不认识");
            }

            String payload = "FINGOLAN-V1|" + nonce + "|" + macId;
            Mac hmac = Mac.getInstance("HmacSHA256");
            hmac.init(new SecretKeySpec(secret, "HmacSHA256"));
            String signature = Base64.encodeToString(
                    hmac.doFinal(payload.getBytes(StandardCharsets.UTF_8)), Base64.NO_WRAP);

            JSONObject body = new JSONObject();
            body.put("v", 1);
            body.put("t", "unlock");
            body.put("nonce", nonce);
            body.put("mac", macId);
            body.put("sig", signature);
            out.write((body.toString() + "\n").getBytes(StandardCharsets.UTF_8));
            out.flush();

            String resultLine = in.readLine();
            if (resultLine == null) {
                return new Result(false, "Mac 在验证时断开了连接");
            }
            JSONObject result = new JSONObject(resultLine);
            if (result.optBoolean("ok", false)) {
                return new Result(true, "已解锁");
            }
            return new Result(false, explain(result.optString("reason", "")));
        } catch (SocketTimeoutException e) {
            return new Result(false, "超时了：Mac 上的 fingo-lan serve 在运行吗？");
        } catch (ConnectException e) {
            return new Result(false, "连不上 " + host + ":" + port + "（防火墙？不在同一网段？）");
        } catch (Exception e) {
            return new Result(false, "出错：" + e.getClass().getSimpleName()
                    + (e.getMessage() == null ? "" : " - " + e.getMessage()));
        } finally {
            try {
                socket.close();
            } catch (Exception ignored) {
            }
        }
    }

    private static String explain(String reason) {
        switch (reason) {
            case "bad_signature":
                return "配对码不对（Mac 上执行 fingo-lan code 看当前配对码）";
            case "bad_challenge":
                return "握手对不上，再点一次";
            case "nonce_expired_or_used":
                return "这次挑战过期了，再点一次";
            case "rate_limited":
                return "失败次数太多，等一分钟再试";
            case "mac_not_locked":
                return "Mac 屏幕没锁，不用解锁";
            case "accessibility_missing":
                return "Mac 上没给「辅助功能」权限（系统设置 > 隐私与安全性 > 辅助功能）";
            case "password_not_set":
                return "Mac 上还没存登录密码（执行 fingo-lan set-password）";
            case "secure_input_active":
                return "Mac 正在安全输入状态，稍后再试";
            case "keyboard_event_failed":
                return "Mac 发送键盘事件失败";
            case "malformed":
            case "unexpected_message":
                return "协议不匹配，版本可能不对";
            default:
                return reason.isEmpty() ? "Mac 拒绝了请求" : reason;
        }
    }
}

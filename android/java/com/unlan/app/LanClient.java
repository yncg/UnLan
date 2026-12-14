package com.unlan.app;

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

/** 和 Mac 上 unlan 服务说话的唯一通道：一行一个 JSON，HMAC-SHA256 挑战应答。 */
public final class LanClient {

    public static final int DEFAULT_PORT = 47123;
    public static final int CODE_LENGTH = 2;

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

    /** 两位数字的配对码：只取数字（全角也认），转成 ASCII 字节当 HMAC 密钥。 */
    public static byte[] decodeCode(String text) {
        StringBuilder digits = new StringBuilder();
        for (char c : text.toCharArray()) {
            int value = Character.digit(c, 10);
            if (value >= 0 && value <= 9) {
                digits.append((char) ('0' + value));
            }
        }
        if (digits.length() != CODE_LENGTH) {
            throw new IllegalArgumentException("code must be 2 digits");
        }
        return digits.toString().getBytes(StandardCharsets.UTF_8);
    }

    public static Result unlock(String host, int port, String code, int timeoutMs) {
        byte[] secret;
        try {
            secret = decodeCode(code);
        } catch (IllegalArgumentException e) {
            return new Result(false, "配对码是 2 位数字");
        }
        if (secret.length != CODE_LENGTH) {
            return new Result(false, "配对码是 2 位数字");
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

            String payload = "UNLAN-V1|" + nonce + "|" + macId;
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
            return new Result(false, "超时了：Mac 上的 unlan serve 在运行吗？");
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
                return "配对码不对（看 Mac 菜单栏面板里的配对码）";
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
                return "Mac 上还没存登录密码（执行 unlan set-password）";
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

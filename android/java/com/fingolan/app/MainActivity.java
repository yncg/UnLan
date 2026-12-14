package com.fingolan.app;

import android.app.Activity;
import android.content.Context;
import android.content.SharedPreferences;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.net.wifi.WifiManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.TextUtils;
import android.view.View;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.TextView;

import java.net.InetAddress;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class MainActivity extends Activity {

    private static final String SERVICE_TYPE = "_fingolan._tcp.";
    private static final String PREFS = "fingolan";

    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService worker = Executors.newSingleThreadExecutor();

    private EditText codeField;
    private EditText hostField;
    private Button unlockButton;
    private TextView statusView;

    private NsdManager nsdManager;
    private WifiManager.MulticastLock multicastLock;
    private boolean resolving;
    private int discoveredPort = -1;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_main);

        codeField = findViewById(R.id.code);
        hostField = findViewById(R.id.host);
        unlockButton = findViewById(R.id.unlock);
        statusView = findViewById(R.id.status);

        SharedPreferences prefs = getSharedPreferences(PREFS, MODE_PRIVATE);
        codeField.setText(prefs.getString("code", ""));
        hostField.setText(prefs.getString("host", ""));

        nsdManager = (NsdManager) getSystemService(Context.NSD_SERVICE);
        acquireMulticastLock();

        unlockButton.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                doUnlock();
            }
        });
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (TextUtils.isEmpty(hostField.getText())) {
            startDiscovery();
        } else {
            setStatus("Mac 地址：" + hostField.getText() + "（来自上次）", false);
        }
    }

    @Override
    protected void onDestroy() {
        stopDiscovery();
        releaseMulticastLock();
        worker.shutdownNow();
        super.onDestroy();
    }

    // MARK: - 解锁

    private void doUnlock() {
        final String code = codeField.getText().toString().trim();
        String rawHost = hostField.getText().toString().trim();
        if (TextUtils.isEmpty(code)) {
            setStatus("先填配对码：Mac 上执行 fingo-lan code", true);
            return;
        }
        if (TextUtils.isEmpty(rawHost)) {
            setStatus("还不知道 Mac 的地址，等下自动发现，或手动填 IP", true);
            startDiscovery();
            return;
        }

        int port = discoveredPort > 0 ? discoveredPort : LanClient.DEFAULT_PORT;
        String host = rawHost;
        int colon = rawHost.lastIndexOf(':');
        if (colon > 0 && rawHost.indexOf(':') == colon) {
            host = rawHost.substring(0, colon);
            try {
                port = Integer.parseInt(rawHost.substring(colon + 1));
            } catch (NumberFormatException ignored) {
            }
        }

        getSharedPreferences(PREFS, MODE_PRIVATE).edit()
                .putString("code", code)
                .putString("host", rawHost)
                .apply();

        hideKeyboard();
        unlockButton.setEnabled(false);
        unlockButton.setText("解锁中…");
        setStatus("正在连接 " + host + ":" + port + " …", false);

        final String targetHost = host;
        final int targetPort = port;
        worker.execute(new Runnable() {
            @Override
            public void run() {
                final LanClient.Result result = LanClient.unlock(targetHost, targetPort, code, 6000);
                main.post(new Runnable() {
                    @Override
                    public void run() {
                        unlockButton.setEnabled(true);
                        unlockButton.setText(R.string.unlock);
                        setStatus(result.message, !result.ok);
                    }
                });
            }
        });
    }

    private void hideKeyboard() {
        InputMethodManager imm = (InputMethodManager) getSystemService(Context.INPUT_METHOD_SERVICE);
        View focus = getCurrentFocus();
        if (imm != null && focus != null) {
            imm.hideSoftInputFromWindow(focus.getWindowToken(), 0);
        }
    }

    // MARK: - Bonjour 发现

    private void startDiscovery() {
        stopDiscovery();
        resolving = false;
        setStatus("正在同一个 WiFi 里找 Mac…", false);
        try {
            nsdManager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, discoveryListener);
        } catch (Exception e) {
            setStatus("启动搜索失败：" + e.getMessage(), true);
        }
    }

    private void stopDiscovery() {
        try {
            nsdManager.stopServiceDiscovery(discoveryListener);
        } catch (Exception ignored) {
        }
    }

    private final NsdManager.DiscoveryListener discoveryListener = new NsdManager.DiscoveryListener() {
        @Override
        public void onStartDiscoveryFailed(String serviceType, int errorCode) {
            setStatus("搜索启动失败（错误码 " + errorCode + "），可以手动填 IP", true);
        }

        @Override
        public void onStopDiscoveryFailed(String serviceType, int errorCode) {
        }

        @Override
        public void onDiscoveryStarted(String serviceType) {
        }

        @Override
        public void onDiscoveryStopped(String serviceType) {
        }

        @Override
        public void onServiceFound(NsdServiceInfo serviceInfo) {
            if (!serviceInfo.getServiceType().contains("_fingolan")) {
                return;
            }
            if (resolving) {
                return;
            }
            resolving = true;
            try {
                nsdManager.resolveService(serviceInfo, resolveListener);
            } catch (Exception e) {
                resolving = false;
            }
        }

        @Override
        public void onServiceLost(NsdServiceInfo serviceInfo) {
        }
    };

    private final NsdManager.ResolveListener resolveListener = new NsdManager.ResolveListener() {
        @Override
        public void onResolveFailed(NsdServiceInfo serviceInfo, int errorCode) {
            resolving = false;
        }

        @Override
        public void onServiceResolved(final NsdServiceInfo serviceInfo) {
            resolving = false;
            final InetAddress address = serviceInfo.getHost();
            if (address == null) {
                return;
            }
            final String ip = address.getHostAddress();
            final int port = serviceInfo.getPort();
            main.post(new Runnable() {
                @Override
                public void run() {
                    discoveredPort = port;
                    hostField.setText(ip);
                    setStatus("找到 " + serviceInfo.getServiceName() + "（" + ip + ":" + port + "）", false);
                }
            });
        }
    };

    // MARK: - 杂项

    private void acquireMulticastLock() {
        try {
            WifiManager wifi = (WifiManager) getApplicationContext().getSystemService(Context.WIFI_SERVICE);
            if (wifi != null) {
                multicastLock = wifi.createMulticastLock("fingolan");
                multicastLock.setReferenceCounted(false);
                multicastLock.acquire();
            }
        } catch (Exception ignored) {
        }
    }

    private void releaseMulticastLock() {
        try {
            if (multicastLock != null && multicastLock.isHeld()) {
                multicastLock.release();
            }
        } catch (Exception ignored) {
        }
    }

    private void setStatus(final String text, final boolean bad) {
        runOnUiThread(new Runnable() {
            @Override
            public void run() {
                statusView.setText(text);
                statusView.setTextColor(getColor(bad ? R.color.bad : R.color.text_dim));
            }
        });
    }
}

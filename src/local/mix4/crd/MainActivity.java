package local.mix4.crd;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.CompoundButton;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public class MainActivity extends Activity {
    private static final String URL_ACCESS = "https://remotedesktop.google.com/access";
    private static final String URL_HEADLESS = "https://remotedesktop.google.com/headless";
    private static final String CTL = "/data/local/crd/crd-ctl.sh";

    private static final int BG_PAGE = 0xFF0E1117;
    private static final int BG_CARD = 0xFF161B22;
    private static final int BORDER_CARD = 0xFF2B3240;
    private static final int BG_INPUT = 0xFF0D1117;
    private static final int TEXT_MAIN = 0xFFF0F6FC;
    private static final int TEXT_MUTED = 0xFF8B949E;
    private static final int ACCENT_BLUE = 0xFF2563EB;
    private static final int ACCENT_TEAL = 0xFF059669;
    private static final int ACCENT_DARK = 0xFF21262D;
    private static final int ACCENT_RED = 0xFFB91C1C;
    private static final int COLOR_OK = 0xFF34D399;
    private static final int COLOR_WARN = 0xFFFBBF24;
    private static final int COLOR_OFF = 0xFF9CA3AF;

    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private final Handler mainHandler = new Handler(Looper.getMainLooper());

    private TextView badgeBinfmt;
    private TextView badgeXvfb;
    private TextView badgeBridge;
    private TextView badgeHost;
    private TextView badgeReg;
    private TextView badgeAdb;
    private TextView badgeNet;
    private TextView logView;
    private EditText authInput;
    private EditText pinInput;
    private CheckBox bootCheck;
    private Button btnRegister;
    private Button btnStart;
    private Button btnStop;
    private boolean suppressBootEvent = false;
    private boolean busy = false;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(buildUi());
        refreshAll();
    }

    @Override
    protected void onResume() {
        super.onResume();
        refreshAll();
    }

    @Override
    protected void onDestroy() {
        super.onDestroy();
        executor.shutdownNow();
    }

    private int dp(int v) {
        return (int) TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_DIP, v, getResources().getDisplayMetrics());
    }

    private GradientDrawable roundedBox(int fill, int stroke, int radiusDp) {
        GradientDrawable gd = new GradientDrawable();
        gd.setColor(fill);
        gd.setCornerRadius(dp(radiusDp));
        if (stroke != 0) {
            gd.setStroke(dp(1), stroke);
        }
        return gd;
    }

    private View buildUi() {
        ScrollView scroll = new ScrollView(this);
        scroll.setBackgroundColor(BG_PAGE);
        scroll.setFillViewport(true);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(dp(16), dp(42), dp(16), dp(28));
        scroll.addView(root, new ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        TextView title = new TextView(this);
        title.setText("MIX4 Chrome 遠端桌面");
        title.setTextColor(TEXT_MAIN);
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 22);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        root.addView(title);

        TextView subtitle = new TextView(this);
        subtitle.setText("雙向整合：控制 Windows / Mac mini ＋ 官方 Linux amd64 手機被控端");
        subtitle.setTextColor(TEXT_MUTED);
        subtitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f);
        subtitle.setPadding(0, dp(4), 0, dp(14));
        root.addView(subtitle);

        // Card 1: Client Mode
        LinearLayout clientCard = makeCard("控制其他電腦（Client 模式）");
        TextView clientDesc = makeMutedText("使用手機端 Chrome 硬體加速 WebRTC 連線，延用已登入 Google 帳號。");
        clientDesc.setPadding(0, 0, 0, dp(10));
        clientCard.addView(clientDesc);

        Button btnOpenCct = makeButton("開啟 Chrome 遠端桌面（全螢幕連線）", ACCENT_BLUE);
        btnOpenCct.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                openChromeCustomTab(URL_ACCESS);
            }
        });
        clientCard.addView(btnOpenCct);

        Button btnOpenTab = makeButton("在 Chrome 一般分頁開啟", ACCENT_DARK);
        LinearLayout.LayoutParams lpTab = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lpTab.topMargin = dp(8);
        btnOpenTab.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                openInChrome(URL_ACCESS);
            }
        });
        clientCard.addView(btnOpenTab, lpTab);
        root.addView(clientCard);

        // Card 2: Host Status & Controls
        LinearLayout statusCard = makeCard("手機被控端狀態（Host 模式）");
        badgeBinfmt = addStatusRow(statusCard, "Linux amd64 / QEMU");
        badgeXvfb = addStatusRow(statusCard, "虛擬螢幕 (Xvfb :20)");
        badgeBridge = addStatusRow(statusCard, "畫面與觸控橋接");
        badgeHost = addStatusRow(statusCard, "CRD 官方主機守護");
        badgeReg = addStatusRow(statusCard, "Google 授權註冊");
        badgeAdb = addStatusRow(statusCard, "USB / 無線偵錯");
        badgeNet = addStatusRow(statusCard, "Wi-Fi 網路");

        LinearLayout rowBtns = new LinearLayout(this);
        rowBtns.setOrientation(LinearLayout.HORIZONTAL);
        LinearLayout.LayoutParams lpRow = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lpRow.topMargin = dp(10);

        btnStart = makeButton("啟動被控端", ACCENT_TEAL);
        btnStop = makeButton("停止", ACCENT_RED);
        Button btnRefresh = makeButton("重新整理", ACCENT_DARK);

        btnStart.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                runCtlAction("正在啟動被控端...", CTL + " start");
            }
        });
        btnStop.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                runCtlAction("正在停止被控端...", CTL + " stop");
            }
        });
        btnRefresh.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                refreshAll();
            }
        });

        rowBtns.addView(btnStart, weightLp(1.3f, 0));
        rowBtns.addView(btnStop, weightLp(0.9f, 8));
        rowBtns.addView(btnRefresh, weightLp(1.0f, 8));
        statusCard.addView(rowBtns, lpRow);

        bootCheck = new CheckBox(this);
        bootCheck.setText("開機自動啟動手機被控端（需先完成註冊，不更動 USB 偵錯設定）");
        bootCheck.setTextColor(TEXT_MAIN);
        bootCheck.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f);
        bootCheck.setPadding(dp(4), dp(10), 0, 0);
        bootCheck.setOnCheckedChangeListener(new CompoundButton.OnCheckedChangeListener() {
            @Override
            public void onCheckedChanged(CompoundButton buttonView, boolean isChecked) {
                if (suppressBootEvent) {
                    return;
                }
                String sub = isChecked ? "enable-boot" : "disable-boot";
                runCtlAction(isChecked ? "已啟用開機自啟" : "已取消開機自啟", CTL + " " + sub);
            }
        });
        statusCard.addView(bootCheck);
        root.addView(statusCard);

        // Card 3: Registration
        LinearLayout regCard = makeCard("Google 授權註冊（讓其他裝置看到這支 MIX 4）");
        TextView regHint = makeMutedText(
                "1. 連上網路並開啟 Google 授權頁面，點「開始」→「下一步」→「授權」。\n"
                + "2. 複製「Debian Linux」方塊內的指令貼到下方，設定 6 位數 PIN 碼後按下註冊。");
        regHint.setPadding(0, 0, 0, dp(10));
        regCard.addView(regHint);

        Button btnHeadless = makeButton("1. 開啟 Google 授權頁面（取得指令）", ACCENT_DARK);
        btnHeadless.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                openInChrome(URL_HEADLESS);
            }
        });
        regCard.addView(btnHeadless);

        authInput = new EditText(this);
        authInput.setHint("貼上完整 Debian Linux 指令或 --code=...");
        authInput.setHintTextColor(0xFF6E7681);
        authInput.setTextColor(TEXT_MAIN);
        authInput.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f);
        authInput.setBackground(roundedBox(BG_INPUT, BORDER_CARD, 8));
        authInput.setPadding(dp(12), dp(10), dp(12), dp(10));
        authInput.setMinLines(3);
        authInput.setMaxLines(5);
        authInput.setGravity(Gravity.TOP | Gravity.START);
        LinearLayout.LayoutParams lpAuth = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lpAuth.topMargin = dp(10);
        regCard.addView(authInput, lpAuth);

        pinInput = new EditText(this);
        pinInput.setHint("連線 PIN 碼（至少 6 位數字，預設 123456）");
        pinInput.setText("123456");
        pinInput.setHintTextColor(0xFF6E7681);
        pinInput.setTextColor(TEXT_MAIN);
        pinInput.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f);
        pinInput.setInputType(InputType.TYPE_CLASS_NUMBER | InputType.TYPE_NUMBER_VARIATION_PASSWORD);
        pinInput.setBackground(roundedBox(BG_INPUT, BORDER_CARD, 8));
        pinInput.setPadding(dp(12), dp(10), dp(12), dp(10));
        LinearLayout.LayoutParams lpPin = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lpPin.topMargin = dp(8);
        regCard.addView(pinInput, lpPin);

        btnRegister = makeButton("2. 註冊並啟動手機被控端", ACCENT_BLUE);
        LinearLayout.LayoutParams lpReg = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lpReg.topMargin = dp(10);
        btnRegister.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                registerAndStart();
            }
        });
        regCard.addView(btnRegister, lpReg);
        root.addView(regCard);

        // Card 4: Live Logs
        LinearLayout logCard = makeCard("即時執行紀錄（host.log / bridge.log）");
        logView = new TextView(this);
        logView.setText("載入中...");
        logView.setTextColor(0xFFD0D7DE);
        logView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f);
        logView.setTypeface(Typeface.MONOSPACE);
        logView.setBackground(roundedBox(BG_INPUT, BORDER_CARD, 8));
        logView.setPadding(dp(10), dp(10), dp(10), dp(10));
        logView.setTextIsSelectable(true);
        logCard.addView(logView);
        root.addView(logCard);

        return scroll;
    }

    private LinearLayout makeCard(String header) {
        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setBackground(roundedBox(BG_CARD, BORDER_CARD, 12));
        card.setPadding(dp(14), dp(14), dp(14), dp(14));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lp.bottomMargin = dp(12);
        card.setLayoutParams(lp);

        TextView tv = new TextView(this);
        tv.setText(header);
        tv.setTextColor(TEXT_MAIN);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f);
        tv.setTypeface(Typeface.DEFAULT_BOLD);
        tv.setPadding(0, 0, 0, dp(8));
        card.addView(tv);
        return card;
    }

    private TextView makeMutedText(String text) {
        TextView tv = new TextView(this);
        tv.setText(text);
        tv.setTextColor(TEXT_MUTED);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f);
        tv.setLineSpacing(dp(2), 1.0f);
        return tv;
    }

    private Button makeButton(String text, int bgColor) {
        Button b = new Button(this);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextColor(TEXT_MAIN);
        b.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f);
        b.setTypeface(Typeface.DEFAULT_BOLD);
        b.setBackground(roundedBox(bgColor, 0, 8));
        b.setPadding(dp(12), dp(10), dp(12), dp(10));
        return b;
    }

    private LinearLayout.LayoutParams weightLp(float weight, int leftMarginDp) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                0, ViewGroup.LayoutParams.WRAP_CONTENT, weight);
        lp.leftMargin = dp(leftMarginDp);
        return lp;
    }

    private TextView addStatusRow(LinearLayout parent, String label) {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setPadding(0, dp(3), 0, dp(3));

        TextView k = new TextView(this);
        k.setText(label);
        k.setTextColor(TEXT_MUTED);
        k.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f);
        row.addView(k, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1.0f));

        TextView v = new TextView(this);
        v.setText("檢查中...");
        v.setTextColor(COLOR_OFF);
        v.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f);
        v.setTypeface(Typeface.DEFAULT_BOLD);
        row.addView(v);

        parent.addView(row);
        return v;
    }

    private void openChromeCustomTab(String url) {
        Intent intent = new Intent(Intent.ACTION_VIEW, Uri.parse(url));
        intent.setPackage("com.android.chrome");
        Bundle extras = new Bundle();
        extras.putBinder("android.support.customtabs.extra.SESSION", null);
        extras.putInt("android.support.customtabs.extra.TOOLBAR_COLOR", 0xFF0E1117);
        extras.putInt("android.support.customtabs.extra.TITLE_VISIBILITY", 1);
        intent.putExtras(extras);
        try {
            startActivity(intent);
        } catch (ActivityNotFoundException e) {
            openInChrome(url);
        }
    }

    private void openInChrome(String url) {
        Intent intent = new Intent(Intent.ACTION_VIEW, Uri.parse(url));
        intent.setPackage("com.android.chrome");
        try {
            startActivity(intent);
        } catch (ActivityNotFoundException e) {
            Intent fallback = new Intent(Intent.ACTION_VIEW, Uri.parse(url));
            startActivity(fallback);
        }
    }

    private void registerAndStart() {
        String codeCmd = authInput.getText().toString().trim();
        String pin = pinInput.getText().toString().trim();
        if (codeCmd.isEmpty()) {
            toast("請先貼上 Google 授權指令或 --code");
            return;
        }
        if (pin.length() < 6) {
            toast("PIN 碼至少需要 6 位數字");
            return;
        }
        String shellCmd = CTL + " register " + sq(codeCmd) + " " + sq(pin) + " && " + CTL + " start";
        runCtlAction("正在向 Google 註冊主機並啟動服務...", shellCmd);
    }

    private static String sq(String s) {
        return "'" + s.replace("'", "'\\''") + "'";
    }

    private void setBusy(final boolean state) {
        busy = state;
        mainHandler.post(new Runnable() {
            @Override
            public void run() {
                btnStart.setEnabled(!state);
                btnStop.setEnabled(!state);
                btnRegister.setEnabled(!state);
            }
        });
    }

    private void runCtlAction(final String notice, final String shellCmd) {
        if (busy) {
            toast("另一個操作正在進行中");
            return;
        }
        toast(notice);
        setBusy(true);
        executor.execute(new Runnable() {
            @Override
            public void run() {
                final String out = runSu(shellCmd);
                final String st = runSu(CTL + " status; echo '---HOST---'; tail -n 12 /data/local/crd/host.log 2>/dev/null; echo '---BRIDGE---'; tail -n 10 /data/local/crd/bridge.log 2>/dev/null");
                mainHandler.post(new Runnable() {
                    @Override
                    public void run() {
                        setBusy(false);
                        applyStatusOutput(st, out);
                    }
                });
            }
        });
    }

    private void refreshAll() {
        executor.execute(new Runnable() {
            @Override
            public void run() {
                final String st = runSu(CTL + " status; echo '---HOST---'; tail -n 12 /data/local/crd/host.log 2>/dev/null; echo '---BRIDGE---'; tail -n 10 /data/local/crd/bridge.log 2>/dev/null");
                mainHandler.post(new Runnable() {
                    @Override
                    public void run() {
                        applyStatusOutput(st, null);
                    }
                });
            }
        });
    }

    private void applyStatusOutput(String raw, String actionOut) {
        Map<String, String> kv = new HashMap<String, String>();
        StringBuilder logs = new StringBuilder();
        if (actionOut != null && !actionOut.trim().isEmpty()) {
            logs.append("[執行結果]\n").append(actionOut.trim()).append("\n\n");
        }
        boolean inLogs = false;
        for (String line : raw.split("\n")) {
            if (line.startsWith("---HOST---") || line.startsWith("---BRIDGE---")) {
                inLogs = true;
                logs.append(line).append("\n");
                continue;
            }
            if (!inLogs && line.contains("=")) {
                int idx = line.indexOf('=');
                kv.put(line.substring(0, idx).trim(), line.substring(idx + 1).trim());
            } else {
                logs.append(line).append("\n");
            }
        }

        setBadge(badgeBinfmt, "1".equals(kv.get("binfmt")), "就緒 (x86_64)", "未掛載");
        setBadge(badgeXvfb, "1".equals(kv.get("xvfb")), "運行中", "未啟動");
        setBadge(badgeBridge, "1".equals(kv.get("bridge")) && "1".equals(kv.get("scrcpy")), "運行中", "未啟動");
        setBadge(badgeHost, "1".equals(kv.get("host")), "運行中", "未啟動");
        setBadge(badgeReg, "1".equals(kv.get("registered")), "已註冊", "尚未註冊（需貼授權碼）");

        String adbEn = kv.get("adb_enabled");
        String adbWifi = kv.get("adb_wifi");
        badgeAdb.setText("USB=" + ("1".equals(adbEn) ? "開" : "關")
                + " / 無線=" + ("1".equals(adbWifi) ? "開" : "關"));
        badgeAdb.setTextColor("0".equals(adbEn) ? COLOR_OK : COLOR_WARN);

        String wifi = kv.get("wifi_ip");
        boolean hasWifi = wifi != null && !"offline".equals(wifi);
        badgeNet.setText(hasWifi ? wifi : "未連線（離線）");
        badgeNet.setTextColor(hasWifi ? COLOR_OK : COLOR_WARN);

        suppressBootEvent = true;
        bootCheck.setChecked("1".equals(kv.get("boot")));
        suppressBootEvent = false;

        String logText = logs.toString().trim();
        logView.setText(logText.isEmpty() ? "(無紀錄)" : logText);
    }

    private void setBadge(TextView tv, boolean ok, String okText, String offText) {
        tv.setText((ok ? "● " : "○ ") + (ok ? okText : offText));
        tv.setTextColor(ok ? COLOR_OK : COLOR_OFF);
    }

    private String runSu(String cmd) {
        StringBuilder sb = new StringBuilder();
        try {
            Process p = new ProcessBuilder("su").redirectErrorStream(true).start();
            OutputStream os = p.getOutputStream();
            os.write((cmd + "\nexit\n").getBytes(StandardCharsets.UTF_8));
            os.flush();
            os.close();
            BufferedReader br = new BufferedReader(
                    new InputStreamReader(p.getInputStream(), StandardCharsets.UTF_8));
            String line;
            while ((line = br.readLine()) != null) {
                sb.append(line).append('\n');
            }
            p.waitFor();
        } catch (Exception e) {
            sb.append("SU ERROR: ").append(e.getMessage());
        }
        return sb.toString();
    }

    private void toast(String msg) {
        Toast.makeText(this, msg, Toast.LENGTH_SHORT).show();
    }
}

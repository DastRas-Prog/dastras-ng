import 'dart:async';
import 'desktop_shell.dart';
import 'platform.dart';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' show AppExitResponse, FontFeature, ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'announce.dart';
import 'apps_page.dart';
import 'config.dart';
import 'core.dart';
import 'inbox_page.dart';
import 'jalali.dart';
import 'qr_pages.dart';
import 'lang.dart';
import 'main.dart' show kAppName, kChannelUser, kSupportUser, openTelegram, openTelegramText;
import 'models.dart';
import 'pal.dart';
import 'service.dart';
import 'settings_page.dart';
import 'theme.dart';
import 'update.dart';
import 'win_core.dart';

String fmtBytes(int b) {
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = b.toDouble();
  var i = 0;
  while (v >= 1024 && i < 4) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(i <= 1 ? 0 : 1)} ${u[i]}';
}

String fmtRate(int b) => '${fmtBytes(b)}/s';
String two(int n) => n.toString().padLeft(2, '0');
String fmtDate(DateTime d) => formatDate(d);

Color pingColor(int? d) {
  if (d == null) return Pal.t4;
  if (d < 150) return Pal.green;
  if (d < 500) return Pal.orange;
  return Pal.red;
}

bool looksLikeConfig(String t) {
  final x = t.trim();
  if (x.isEmpty || x.length > 20000) return false;
  const schemes = ['vless://', 'vmess://', 'trojan://', 'ss://', 'hy2://', 'hysteria2://', 'hysteria://', 'tuic://', 'wireguard://', 'socks://'];
  final low = x.toLowerCase();
  for (final s in schemes) {
    if (low.startsWith(s)) return true;
  }
  return !x.contains('\n') && !x.contains(' ') && (low.startsWith('http://') || low.startsWith('https://')) && x.length > 24;
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  final store = Store();
  bool ready = false;
  bool busy = false;
  bool preparing = false;
  bool cancel = false;
  String phase = ''; // '' | updating | testing | switching
  DateTime? connectedAt;
  int tab = 0; // 0 home, 1 servers, 2 apps, 3 inbox, 4 settings
  int _inboxMark = -1;
  String status = 'stopped';
  String? lastShownError;
  String? clipCand;
  Announcement? annCand;
  UpdateInfo? updCand;
  DateTime _lastUpd = DateTime.fromMillisecondsSinceEpoch(0);
  Traffic traffic = Traffic.zero;
  final List<int> downHist = [];
  Timer? timer;
  Timer? refreshTimer;
  AppLifecycleListener? _exitListener;
  bool _refreshing = false;
  DateTime _lastAnn = DateTime.fromMillisecondsSinceEpoch(0);

  bool get running => status == 'running';
  bool get starting => status == 'starting';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    refreshTimer?.cancel();
    _exitListener?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && ready) {
      _detectNet();
      _maybeRefresh();
      _checkClipboard();
      _checkAnn();
    }
  }

  Future<void> _init() async {
    try {
      await store.load().timeout(const Duration(seconds: 15));
    } catch (_) {}
    if (isDesktop) {
      await WinCore.cleanupStale(); // undo anything a crashed session left behind
      DesktopShell.handlers(onToggle: () => _toggle(), onExit: () async {
        await Core.stop();
        await WinCore.stopWidget();
      });
      if (Platform.isWindows && store.speedWidget) WinCore.startWidget(bits: store.speedBits);
      // closing the window must always restore the user's proxy settings
      _exitListener = AppLifecycleListener(onExitRequested: () async {
        await Core.stop();
        return AppExitResponse.exit; // the speed widget keeps running (it ends with Quit or when the app is killed)
      });
      // the core could not be revived: move on to the next server
      WinCore.onUnhealthy = () {
        if (!mounted || store.nodes.length < 2) return;
        for (var k = 1; k <= store.nodes.length; k++) {
          final i = (store.selected + k) % store.nodes.length;
          if (!store.nodes[i].isInfo) {
            _select(i, user: false);
            break;
          }
        }
      };
    }
    try {
      status = await Core.status();
    } catch (_) {}
    try {
      _xrayVer = prettyXray(await rootBundle.loadString('assets/xray_version.txt'));
    } catch (_) {}
    if (!mounted) return;
    setState(() => ready = true);
    timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    _checkClipboard();
    _detectNet();
    _checkWarn();
    // every time the app opens
    if (store.autoUpdate && store.subs.isNotEmpty) _refreshSubs(silent: true);
    _checkAnn();
    Future.delayed(const Duration(seconds: 4), _checkAppUpdate);
    refreshTimer = Timer.periodic(const Duration(minutes: 2), (_) {
      _maybeRefresh();
      _checkAnn();
      _checkAppUpdate();
      _detectNet();
    });
    if (store.connectOnOpen && !running && !starting && (store.nodes.isNotEmpty || store.subs.isNotEmpty)) {
      _toggle();
    }
  }

  bool get _stale {
    if (!store.autoUpdate || store.subs.isEmpty) return false;
    if (store.updatedMs == 0) return true;
    if (store.updateEveryMin <= 0) return false; // only the first open of each day
    final age = DateTime.now().millisecondsSinceEpoch - store.updatedMs;
    return age >= store.updateEveryMin * 60000;
  }

  /// True the first time the app opens on a new calendar day.
  bool get _newDay {
    if (!store.autoUpdate || store.subs.isEmpty) return false;
    if (store.updatedMs == 0) return true;
    final u = DateTime.fromMillisecondsSinceEpoch(store.updatedMs);
    final n = DateTime.now();
    return u.year != n.year || u.month != n.month || u.day != n.day;
  }

  // ---------- app update (new release on GitHub) ----------

  /// Puts a "new version" message in the inbox (once per version) and posts one notification.
  Future<void> _addUpdateMessage(UpdateInfo u) async {
    final id = 1000000 + u.build;
    if (store.annDeleted.contains(id)) return;
    final list = (jsonDecode(store.sysJson) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    if (list.any((m) => m['id'] == id)) return;
    list.insert(0, {
      'id': id,
      'title': tr('update_available'),
      'body': '${tr('version')} ${u.tag}${u.notes.trim().isEmpty ? '' : '\n${u.notes.trim()}'}',
      'url': kUpdateUrl,
      'date': formatDate(DateTime.now()),
    });
    store.sysJson = jsonEncode(list.take(10).toList());
    if (store.updNotified < u.build) {
      store.updNotified = u.build;
      try {
        await Core.notify(tr('update_available'), '${tr('version')} ${u.tag}', id: 3002);
      } catch (_) {}
    }
    await store.save();
    if (mounted) setState(() {});
  }

  Future<void> _checkAppUpdate() async {
    if (kBuild == 0) return; // local dev build
    if (DateTime.now().difference(_lastUpd).inHours < 6) return;
    _lastUpd = DateTime.now();
    try {
      final u = await checkUpdate();
      if (u != null && mounted) {
        setState(() => updCand = u);
        _addUpdateMessage(u);
      }
    } catch (_) {}
  }

  /// Subscription refresh: once when the app opens (if older than 3 hours) and then every 3 hours.
  Future<void> _maybeRefresh() async {
    if (!_stale || _refreshing) return;
    await _refreshSubs(silent: true);
  }

  // ---------- announcements (messages to customers) ----------

  int get _unread {
    final items = allMessages(store.annJson, store.sysJson);
    return items.where((a) => !store.annDeleted.contains(a.id) && !store.annReadIds.contains(a.id)).length;
  }

  Future<void> _checkAnn() async {
    if (!store.announceOn) return;
    if (DateTime.now().difference(_lastAnn).inMinutes < 10) return;
    _lastAnn = DateTime.now();
    try {
      final raw = await Core.announceCheck(kAnnounceUrls, notify: false);
      if (raw == null) return;
      final items = parseAnnouncements(raw);
      store.annJson = raw;
      if (items.isEmpty) {
        if (store.annRead == -1) store.annRead = 0;
        await store.save();
        return;
      }
      if (store.annRead == -1) {
        store.annRead = 0; // first run: old messages count as read, do not flood the user
        store.annReadIds.addAll(items.map((a) => a.id));
      } else {
        final fresh = items.where((a) => !store.annDeleted.contains(a.id) && !store.annReadIds.contains(a.id)).toList();
        if (fresh.isNotEmpty && mounted) annCand = fresh.first;
      }
      await store.save();
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _markAllRead() async {
    final items = allMessages(store.annJson, store.sysJson);
    for (final a in items) {
      if (!store.annDeleted.contains(a.id)) store.annReadIds.add(a.id);
    }
    annCand = null;
    await store.save();
    if (mounted) setState(() {});
  }

  Future<void> _poll() async {
    try {
      await _pollInner();
    } catch (_) {}
  }

  Future<void> _pollInner() async {
    final s = await Core.status();
    if (!mounted) return;
    var t = traffic;
    if (s == 'running') {
      t = await Core.stats();
      downHist.add(t.down);
      if (downHist.length > 40) downHist.removeAt(0);
    } else {
      if (downHist.isNotEmpty) downHist.clear();
      t = Traffic.zero;
    }
    if (!mounted) return;
    if (s == 'running') {
      connectedAt ??= DateTime.now();
    } else {
      connectedAt = null;
    }
    if (s == 'stopped' && status != 'stopped') _detectNet();
    if (Platform.isAndroid) _watchHealth(s, t);
    if (_smartUsed && s.startsWith('error')) {
      _smartUsed = false;
      store.smartKeep = false; // this device/core did not accept the smart configuration
      store.save();
      _toast(tr('smart_failed'));
    }
    if (isDesktop && (s == 'running') != (status == 'running')) DesktopShell.setConnected(s == 'running');
    if (s == 'running' && status != 'running' && store.nodes.isNotEmpty && store.selected < store.nodes.length) {
      store.lastKey = store.nodes[store.selected].key; // remember the server we connected to
      store.save();
    }
    if (s != status || s == 'running' || t.down != traffic.down || t.up != traffic.up) {
      setState(() {
        status = s;
        traffic = t;
      });
    }
    if (s.startsWith('error:') && s != lastShownError) {
      lastShownError = s;
      _toast('${tr('error')}: ${s.substring(6)}');
    }
  }

  Future<void> _checkClipboard() async {
    if (!store.clipboardWatch) return;
    try {
      final d = await Clipboard.getData('text/plain');
      final t = d?.text?.trim();
      if (t == null || t.isEmpty || t == store.lastClip) return;
      if (!looksLikeConfig(t)) return;
      if (mounted) setState(() => clipCand = t);
    } catch (_) {}
  }

  void _toast(String m) {
    if (!mounted) return;
    Toast.show(context, m, ms: m.length > 48 ? 3200 : 1600);
  }

  // ---------- connect flow ----------

  Future<void> _toggle() async {
    if (preparing) {
      cancel = true;
      return;
    }
    if (running || starting) {
      await Core.stop();
      return;
    }
    if (store.nodes.isEmpty && store.subs.isEmpty) {
      _toast(tr('need_config'));
      return;
    }
    preparing = true;
    cancel = false;
    try {
      // 1) refresh the subscription every time the user connects (a slow or blocked address never holds the connection back)
      if (store.subs.isNotEmpty) {
        setState(() => phase = 'updating');
        try {
          await _refreshSubs(silent: true).timeout(const Duration(seconds: 8));
        } catch (_) {}
      }
      if (cancel) return;
      if (store.nodes.isEmpty) {
        _toast(tr('need_config'));
        return;
      }
      // 2) pick the best, most stable server
      if (store.autoSelect && store.nodes.length > 1) {
        setState(() => phase = 'testing');
        try {
          await _autoSelect().timeout(const Duration(seconds: 20));
        } catch (_) {}
      }
      if (cancel) return;
      await _startSelected();
    } finally {
      preparing = false;
      if (mounted) setState(() => phase = '');
    }
  }

  Future<void> _startSelected() async {
    if (store.nodes.isEmpty) return;
    if (store.selected >= store.nodes.length) store.selected = 0;
    lastShownError = null;
    final node = store.nodes[store.selected];
    String cfg;
    final usePool = store.autoSelect && store.smartKeep && _smartPool.isNotEmpty;
    _smartUsed = usePool;
    try {
      cfg = buildConfig(node.ob, store, pool: usePool ? _smartPool : const []);
    } catch (e) {
      _toast('${tr('error')}: $e');
      return;
    }
    final res = await Core.start(
      cfg,
      mode: store.perAppMode,
      apps: store.perAppList.toList(),
      dns: dnsList(store),
      ipv6: store.ipv6,
      mtu: store.mtu,
      lang: langN.value,
      announceUrls: store.announceOn ? kAnnounceUrls : const [],
    );
    if (res == 'denied') _toast(tr('vpn_denied'));
  }

  /// Tapping another server: if already connected, switch to it automatically.
  /// Tapping a server makes it the manual choice and connects to it right away.
  Future<void> _select(int i, {bool user = true}) async {
    if (i < 0 || i >= store.nodes.length || store.nodes[i].isInfo) return; // account-info entries are not servers
    HapticFeedback.selectionClick();
    final changed = i != store.selected;
    store.selected = i;
    if (user) store.autoSelect = false; // choosing a server yourself means manual mode
    store.lastKey = store.nodes[i].key;
    await store.save();
    if (mounted) setState(() {});
    if (preparing) return;
    if (running || starting) {
      if (changed) await _switchServer();
    } else {
      preparing = true;
      try {
        await _startSelected();
      } finally {
        preparing = false;
        if (mounted) setState(() {});
      }
    }
  }

  Future<void> _switchServer() async {
    preparing = true;
    if (mounted) setState(() => phase = 'switching');
    try {
      await Core.stop();
      for (var k = 0; k < 40; k++) {
        await Future.delayed(const Duration(milliseconds: 150));
        if (await Core.status() == 'stopped') break;
      }
      await Future.delayed(const Duration(milliseconds: 600));
      await _startSelected();
    } finally {
      preparing = false;
      if (mounted) setState(() => phase = '');
    }
  }

  /// TCP-tests every server (fast, parallel), then runs a real delay test on the
  /// best candidates and picks the lowest delay, penalising unstable ones.
  /// What the phone is connected with: mci | irancell | rightel | cell | wired (Wi-Fi / ADSL) | '' (unknown).
  Future<String> _kindNow() async {
    try {
      final n = await Core.network();
      if (n.type == 'cellular') {
        if (n.plmn == '43211') return 'mci';
        if (n.plmn == '43235') return 'irancell';
        if (n.plmn == '43220') return 'rightel';
        return 'cell';
      }
      return n.type == 'none' ? '' : 'wired';
    } catch (_) {
      return '';
    }
  }

  int? _tail(Node n) {
    final m = RegExp(r'(\d+)\s*$').firstMatch(n.name.trim());
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  /// Tests every server (the numbers appear in the list one by one), then picks by the lowest ping.
  /// Hamrah-e-Aval strongly prefers servers ending in 1; Irancell and Wi-Fi/ADSL strongly prefer servers ending in 2
  /// (about 95 % of the time; only when that group is clearly terrible does another server win).
  /// The 4 next best servers are kept ready (smart mode).
  Future<void> _autoSelect() async {
    final nodes = store.nodes;
    _smartPool = [];
    setState(() {
      _liveSort = true;
      for (final n in nodes) {
        n.tcp = null;
        n.real = null;
        n.stat = null;
        n.tested = false;
      }
    });
    try {
      await tcpPingAll(nodes, samples: 3, onResult: () {
        if (mounted) setState(() {});
      });
    } finally {
      _liveSort = false;
    }
    if (cancel) return;
    final kind = await _kindNow();
    final want = kind == 'mci' ? 1 : ((kind == 'irancell' || kind == 'wired') ? 2 : 0);
    final scored = <(double, int)>[];
    for (var i = 0; i < nodes.length; i++) {
      final n = nodes[i];
      if (n.isInfo || _penalized(n)) continue;
      final st = n.stat;
      if (st == null || st.ok == 0) continue; // did not answer
      scored.add((st.min.toDouble() + (st.total - st.ok) * 800 + (st.max - st.min) * 0.5, i));
    }
    if (scored.isEmpty) {
      if (mounted) setState(() {});
      return; // nothing answered: keep the current choice
    }
    scored.sort((a, b) => a.$1.compareTo(b.$1));
    var ranked = scored;
    if (want != 0) {
      final pref = scored.where((e) => _tail(nodes[e.$2]) == want).toList();
      if (pref.isNotEmpty && pref.first.$1 <= scored.first.$1 * 2.2 + 60) {
        ranked = [...pref, ...scored.where((e) => _tail(nodes[e.$2]) != want)];
      }
    }
    var best = ranked.first.$2;
    // keep the server automatic mode picked last time unless another one is clearly better (20 ms and 30 %)
    final li = nodes.indexWhere((n) => n.key == store.lastAutoKey);
    if (li >= 0) {
      for (final e in ranked) {
        if (e.$2 == li && e.$1 <= ranked.first.$1 + math.max(20.0, ranked.first.$1 * 0.3)) best = li;
      }
    }
    _smartPool = [
      for (final e in ranked)
        if (e.$2 != best) nodes[e.$2].ob
    ].take(math.max(1, store.keepTop - 1)).toList();
    final bestKey = nodes[best].key;
    // sort the list by the measured ping so what you see matches the choice
    final order = List<int>.generate(nodes.length, (i) => i)..sort(_byDelay);
    store.nodes = [for (final i in order) nodes[i]];
    store.selected = store.nodes.indexWhere((n) => n.key == bestKey);
    store.lastAutoKey = bestKey;
    await store.save();
    if (mounted) setState(() {});
  }

  Future<void> _refreshSubs({bool silent = false}) async {
    if (store.subs.isEmpty) {
      if (!silent) _toast(tr('no_sub'));
      return;
    }
    if (_refreshing) return;
    _refreshing = true;
    if (!silent && mounted) setState(() => busy = true);
    try {
      final selKey = store.nodes.isNotEmpty && store.selected < store.nodes.length
          ? store.nodes[store.selected].key
          : null;
      final old = {for (final n in store.nodes) n.key: n};
      final all = <Node>[];
      final failed = <String>[];
      Object? firstErr;
      for (final url0 in List<String>.from(store.subs)) {
        var url = url0;
        try {
          final r = await fetchAndParse(url, preferJson: store.panelTuning || _isOurSub(url), fallback: store.subMeta[url]?['fb'] as String?);
          // the panel moved to a new address (used when the old domain gets blocked)
          final mv = r.movedTo;
          if (mv != null && mv.startsWith('http') && mv != url) {
            final i = store.subs.indexOf(url);
            if (i >= 0) store.subs[i] = mv;
            if (store.subMeta.containsKey(url)) store.subMeta[mv] = store.subMeta.remove(url)!;
            url = mv;
          }
          for (final o in r.obs) {
            final n = Node(o, 'sub')..subUrl = url;
            final p = old[n.key];
            if (p != null) {
              n.tcp = p.tcp;
              n.real = p.real;
              n.stat = p.stat;
              n.tested = p.tested;
            }
            all.add(n);
          }
          final meta = <String, dynamic>{'t': (r.title ?? '').trim().isNotEmpty ? r.title!.trim() : store.titleFor(url)};
          final fb = r.fallbackUrl ?? store.subMeta[url]?['fb'];
          if (fb != null) meta['fb'] = fb;
          if (r.info != null) {
            meta['u'] = r.info!.used;
            meta['tot'] = r.info!.total;
            meta['e'] = r.info!.expire;
          }
          store.subMeta[url] = meta;
        } catch (e) {
          failed.add(url);
          firstErr ??= e;
        }
      }
      if (failed.length == store.subs.length && firstErr != null) throw firstErr;
      // servers of a subscription that could not be refreshed stay as they were
      final firstSub = store.subs.isEmpty ? '' : store.subs.first;
      store.nodes = [
        ...store.nodes.where((n) => n.src != 'sub' || failed.contains(n.subUrl ?? firstSub)),
        ...all,
      ];
      final idx = selKey == null ? -1 : store.nodes.indexWhere((n) => n.key == selKey);
      store.selected = idx >= 0 ? idx : 0;
      store.updatedMs = DateTime.now().millisecondsSinceEpoch;
      await store.save();
      _checkWarn();
      if (!silent) {
        _toast(failed.isEmpty
            ? '${tr('sub_updated')} (${all.length} ${tr('configs_n')})'
            : '${tr('sub_updated')} · ${failed.length} ${tr('sub_failed')}');
      }
    } catch (e) {
      if (!silent) _toast('${tr('error')}: ${_friendly(e)}');
    } finally {
      _refreshing = false;
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _addText(String text) async {
    text = text.trim();
    if (text.isEmpty) return;
    final isSub = !text.contains('\n') && (text.startsWith('http://') || text.startsWith('https://'));
    final host = isSub ? (Uri.tryParse(text)?.host.toLowerCase() ?? '') : '';
    if (isSub && const ['t.me', 'telegram.me', 'telegram.dog', 'instagram.com', 'www.instagram.com', 'youtube.com', 'www.youtube.com', 'youtu.be'].contains(host)) {
      _toast(tr('not_a_sub'));
      return;
    }
    if (isSub && text.startsWith('http://') && store.httpsOnly) {
      _toast(tr('https_only_warn'));
      return;
    }
    setState(() => busy = true);
    try {
      if (isSub) {
        if (!store.subs.contains(text)) store.subs.add(text);
        await store.save();
        await _refreshSubs();
      } else {
        final obs = await convert(text);
        final lines = text.split(RegExp(r'[\r\n]+')).map((e) => e.trim()).where((e) => e.contains('://')).toList();
        store.nodes.addAll([
          for (var k = 0; k < obs.length; k++) Node(obs[k], 'manual')..link = (obs.length == lines.length ? lines[k] : null),
        ]);
        await store.save();
        _toast('${obs.length} ${tr('added_n')}');
      }
    } catch (e) {
      _toast('${tr('error')}: ${_friendly(e)}');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  bool _liveSort = false;

  // ---------- fast failover: a dead server is replaced within seconds ----------
  int _stall = 0; // seconds of "we send but nothing comes back"
  bool _probing = false;
  DateTime _lastFailover = DateTime.fromMillisecondsSinceEpoch(0);
  final Map<String, DateTime> _penalty = {}; // server key -> avoided until

  bool _penalized(Node n) {
    final u = _penalty[n.key];
    return u != null && u.isAfter(DateTime.now());
  }

  /// Xray itself cannot move on after a failed connection, so the app watches for it:
  /// data goes out but nothing comes back -> one quick check through the tunnel -> next server.
  void _watchHealth(String s, Traffic t) {
    if (s != 'running' || preparing || _probing || store.perAppMode == 'include') {
      _stall = 0;
      return;
    }
    if (t.up > 200 && t.down < 100) {
      _stall++;
    } else {
      _stall = 0;
    }
    if (_stall >= 6) {
      _stall = 0;
      _probeAndFailover();
    }
  }

  Future<bool> _tunnelAlive() async {
    try {
      final r = await http.get(Uri.parse('http://connectivitycheck.gstatic.com/generate_204')).timeout(const Duration(seconds: 4));
      return r.statusCode == 204 || r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<void> _probeAndFailover() async {
    if (_probing) return;
    _probing = true;
    try {
      var ok = false;
      for (var k = 0; k < 2 && !ok; k++) {
        ok = await _tunnelAlive();
        if (!ok) await Future.delayed(const Duration(seconds: 2));
      }
      if (ok || !mounted) return;
      final net = await Core.network();
      if (net.type == 'none') return; // the phone itself has no internet: the server is not to blame
      if (DateTime.now().difference(_lastFailover) < const Duration(seconds: 30)) return;
      if (store.nodes.isEmpty || store.selected >= store.nodes.length) return;
      _lastFailover = DateTime.now();
      final cur = store.nodes[store.selected];
      _penalty[cur.key] = DateTime.now().add(const Duration(minutes: 10));
      if (!store.autoSelect) {
        _toast(tr('server_down')); // the user chose this server by hand: only tell them
        return;
      }
      // the servers kept ready come first, then the rest by speed
      final all = [
        for (var i = 0; i < store.nodes.length; i++)
          if (i != store.selected && !store.nodes[i].isInfo && !_penalized(store.nodes[i])) i
      ];
      final ready = <int>[
        for (final o in _smartPool)
          for (final i in all)
            if (identical(store.nodes[i].ob, o)) i
      ];
      final rest = all.where((i) => !ready.contains(i)).toList()..sort(_byDelay);
      final order = [...ready, ...rest];
      if (order.isEmpty) return;
      final pick = order.first;
      _smartPool.removeWhere((o) => identical(o, store.nodes[pick].ob) || identical(o, cur.ob));
      _toast('${tr('failover')} ${store.nodes[pick].name}');
      await _select(pick, user: false);
    } finally {
      _probing = false;
    }
  }
  List<Map<String, dynamic>> _smartPool = [];
  bool _smartUsed = false;

  Future<void> _ping() async {
    if (store.nodes.isEmpty) return;
    if ((running || starting) && !isDesktop) {
      _toast(tr('disconnect_first'));
      return;
    }
    setState(() {
      busy = true;
      _liveSort = true; // the list re-orders itself while the results arrive
      for (final n in store.nodes) {
        n.tcp = null;
        n.real = null;
        n.stat = null;
        n.tested = false;
      }
    });
    try {
      final selKey = store.nodes[store.selected].key;
      if (store.pingMode != 'real' || isDesktop) {
        await tcpPingAll(store.nodes, samples: 3, onResult: () {
          if (mounted) setState(() {});
        });
      }
      if (store.pingMode != 'real' && !isDesktop && !(running || starting)) {
        final dead = store.nodes.where((n) => !n.isInfo && n.tcp == null).toList();
        if (dead.isNotEmpty) {
          for (final n in dead) {
            n.tested = false;
          }
          if (mounted) setState(() {});
          await pingReal(dead, store.testUrl, onResult: () {
            if (mounted) setState(() {});
          });
          for (final n in dead) {
            n.tested = true;
          }
        }
      }
      if (store.pingMode == 'real' && !isDesktop) {
        if (running || starting) {
          _toast(tr('disconnect_first'));
        } else {
          final fast = await pingAllReal(store.nodes, store, budget: const Duration(seconds: 18), onResult: () {
            if (mounted) setState(() {});
          });
          if (!fast) {
            await pingReal(store.nodes, store.testUrl, onResult: () {
              if (mounted) setState(() {});
            });
          }
        }
      }
      if (store.nodes.any((n) => !n.isInfo && n.delay != null)) {
        final order = List<int>.generate(store.nodes.length, (i) => i)..sort(_byDelay);
        store.nodes = [for (final i in order) store.nodes[i]];
        final idx = store.nodes.indexWhere((n) => n.key == selKey);
        final firstReal = store.nodes.indexWhere((n) => !n.isInfo);
        store.selected = store.autoSelect ? (firstReal < 0 ? 0 : firstReal) : (idx >= 0 ? idx : 0);
      }
      await store.save();
    } catch (e) {
      _toast('${tr('error')}: $e');
    } finally {
      _liveSort = false;
      if (mounted) setState(() => busy = false);
    }
  }

  /// Fastest first, failed last, account-info entries at the very end.
  int _byDelay(int a, int b) {
    final x = store.nodes[a].isInfo ? null : store.nodes[a].delay;
    final y = store.nodes[b].isInfo ? null : store.nodes[b].delay;
    if (x == null && y == null) return a.compareTo(b);
    if (x == null) return 1;
    if (y == null) return -1;
    final c = x.compareTo(y);
    return c != 0 ? c : a.compareTo(b);
  }

  // ---------- dialogs / sheets ----------

  void _nodeDetails(int i) {
    final n = store.nodes[i];
    showModalBottomSheet(
      context: context,
      backgroundColor: Pal.dialog,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(n.name, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: Pal.t1)),
            const SizedBox(height: 6),
            Text(n.subtitle, style: TextStyle(color: Pal.t2)),
            if (n.address.isNotEmpty) ...[
              const SizedBox(height: 4),
              Row(children: [
                Directionality(textDirection: TextDirection.ltr, child: Text(n.address, style: TextStyle(color: Pal.t2))),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: tr('copy_address'),
                  icon: Icon(Icons.copy_rounded, size: 18, color: Pal.cyan),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: n.address));
                    _toast(tr('copied'));
                  },
                ),
              ]),
            ],
            if (n.tcp != null || n.real != null) ...[
              const SizedBox(height: 8),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(
                  'TCP: ${n.tcp != null ? '${n.tcp} ms' : '—'}    URL: ${n.real != null ? '${n.real} ms' : '—'}',
                  style: TextStyle(color: Pal.t2),
                ),
              ),
            ],
            if (n.link != null) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                OutlinedButton.icon(
                  onPressed: () => showQrDialog(context, n.name, n.link!),
                  icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                  label: const Text('QR'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: n.link!));
                    _toast(tr('copied'));
                  },
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: Text(tr('copy_link')),
                ),
                OutlinedButton.icon(
                  onPressed: () => Core.share(n.link!),
                  icon: const Icon(Icons.share_rounded, size: 18),
                  label: Text(tr('share')),
                ),
              ]),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                icon: Icon(Icons.delete_outline_rounded, color: Pal.red),
                label: Text(tr('delete'), style: TextStyle(color: Pal.red)),
                onPressed: () async {
                  Navigator.pop(ctx);
                  store.nodes.removeAt(i);
                  if (store.selected >= store.nodes.length) store.selected = 0;
                  await store.save();
                  if (mounted) setState(() {});
                },
              ),
            ),
          ]),
        ),
      ),
    );
  }

  // ---------- connection type (operator) ----------

  String _xrayVer = '';
  String _netLabel = '';
  String? _wifiIsp;
  DateTime _ispAt = DateTime.fromMillisecondsSinceEpoch(0);

  String _friendly(Object e) {
    final t = e.toString();
    if (t.contains('SocketException') ||
        t.contains('Network is unreachable') ||
        t.contains('Failed host lookup') ||
        t.contains('TimeoutException') ||
        t.contains('HandshakeException') ||
        t.contains('unreachable')) {
      return tr('sub_unreachable');
    }
    if (t.contains('not a subscription')) return tr('sub_not_sub');
    return t;
  }

  Future<void> _detectNet() async {
    if (!store.showNet) {
      if (_netLabel.isNotEmpty && mounted) setState(() => _netLabel = '');
      return;
    }
    try {
      final n = await Core.network();
      String label;
      if (n.type == 'cellular') {
        switch (n.plmn) {
          case '43211':
            label = tr('net_mci');
            break;
          case '43235':
            label = tr('net_irancell');
            break;
          case '43220':
            label = tr('net_rightel');
            break;
          default:
            label = tr('net_cell');
        }
      } else if (n.type == 'none') {
        label = tr('net_none');
      } else {
        final base = n.type == 'wifi' && !isDesktop ? tr('net_wifi') : tr('net_other');
        label = _wifiIsp == null ? base : '$base · $_wifiIsp';
        // with the VPN on we would see the VPN server, so only ask while it is off
        if (!running && !starting && DateTime.now().difference(_ispAt).inMinutes >= 5) {
          _ispAt = DateTime.now();
          final isp = await lookupIsp();
          if (isp != null) {
            _wifiIsp = isp;
            label = '$base · $isp';
          }
        }
      }
      if (mounted && label != _netLabel) setState(() => _netLabel = label);
    } catch (_) {}
  }

  /// Round power button that floats above the tab bar on every page except Home (which has the big one).
  Widget _floatPower() {
    final busy = starting || preparing;
    final color = running ? Pal.green : (busy ? Pal.orange : Pal.accent);
    return Material(
      color: Colors.transparent,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: busy ? null : () => _toggle(),
        child: Container(
          width: 56,
          height: 56,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Pal.card,
            border: Border.all(color: color.withValues(alpha: 0.85), width: 2.2),
            boxShadow: [BoxShadow(color: color.withValues(alpha: running ? 0.45 : 0.22), blurRadius: running ? 20 : 12, spreadRadius: 1)],
          ),
          child: busy
              ? SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.6, color: color))
              : Icon(Icons.power_settings_new_rounded, size: 30, color: color),
        ),
      ),
    );
  }

  Widget _smartChip() {
    if (!(store.autoSelect && store.smartKeep && _smartPool.isNotEmpty)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: _smartSheet,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.bolt_rounded, size: 16, color: Pal.orange),
            const SizedBox(width: 6),
            Text('${tr('smart_on')} · ${_smartPool.length + 1}', style: TextStyle(fontSize: 12.5, color: Pal.t3)),
            Icon(Icons.expand_more_rounded, size: 16, color: Pal.t3),
          ]),
        ),
      ),
    );
  }

  /// The server in use and the ones waiting next to it.
  void _smartSheet() {
    final rows = <(Node, bool)>[];
    if (store.nodes.isNotEmpty && store.selected < store.nodes.length) rows.add((store.nodes[store.selected], true));
    for (final o in _smartPool) {
      for (final n in store.nodes) {
        if (identical(n.ob, o)) rows.add((n, false));
      }
    }
    showModalBottomSheet(
      context: context,
      backgroundColor: Pal.dialog,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('smart_list'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Pal.t1)),
            const SizedBox(height: 10),
            for (final r in rows)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: FlagIcon(r.$1.countryCode, size: 26),
                title: Text(r.$1.name, style: TextStyle(fontWeight: FontWeight.w600, color: Pal.t1)),
                subtitle: Text(r.$1.subtitle, style: TextStyle(fontSize: 11, color: Pal.t4)),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (r.$1.delay != null) Text('${r.$1.delay}ms', textDirection: TextDirection.ltr, style: TextStyle(color: Pal.t2)),
                  const SizedBox(width: 8),
                  Text(r.$2 ? tr('active_tag') : tr('standby_tag'),
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: r.$2 ? Pal.green : Pal.accent)),
                ]),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _netChip() {
    if (_netLabel.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.network_check_rounded, size: 16, color: Pal.cyan),
        const SizedBox(width: 6),
        Text('${tr('network_now')}: $_netLabel', style: TextStyle(fontSize: 12.5, color: Pal.t3)),
      ]),
    );
  }

  // ---------- account warning (low data / about to expire) ----------

  String _today() {
    final n = DateTime.now();
    return '${n.year}-${n.month}-${n.day}';
  }

  String? get _warnText {
    final i = store.info;
    if (i == null) return null;
    final parts = <String>[];
    if (i.total > 0) {
      final left = i.total - i.used;
      if (left <= 2 * 1024 * 1024 * 1024) {
        parts.add(left <= 0 ? tr('warn_data_over') : '${tr('warn_data_left')}: ${fmtBytes(left)}');
      }
    }
    if (i.expire > 0) {
      final secs = i.expire - DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (secs <= 2 * 86400) {
        parts.add(secs <= 0 ? tr('warn_expired') : '${tr('warn_days_left')}: ${(secs / 86400).ceil()} ${tr('days')}');
      }
    }
    return parts.isEmpty ? null : parts.join(' • ');
  }

  bool get _warnVisible => _warnText != null && store.warnDismissDay != _today();

  static const _supportMsg = 'درود وقت بخیر، اکانت من داره تموم میشه لطفا اکانت منو شارژ کنید.';

  /// Opens the support chat in Telegram with the recharge message ready (also copied).
  Future<void> _contactSupport() async {
    await Clipboard.setData(const ClipboardData(text: _supportMsg));
    _toast(tr('support_msg_copied'));
    await openTelegramText(kSupportUser, _supportMsg);
  }

  /// At most one system notification per day.
  Future<void> _checkWarn() async {
    final w = _warnText;
    if (w == null || store.warnedDay == _today()) return;
    store.warnedDay = _today();
    await store.save();
    try {
      await Core.notify(tr('warn_title'), '$w\n${tr('warn_notify_body')}', id: 3001);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Widget _warnBanner() => _banner(
        icon: Icons.warning_amber_rounded,
        tint: Pal.orange,
        text: '${tr('warn_title')}: ${_warnText ?? ''}',
        action: tr('warn_charge'),
        onAction: _contactSupport,
        onClose: () async {
          store.warnDismissDay = _today();
          await store.save();
          if (mounted) setState(() {});
        },
      );

  /// Automatic = best server is picked for you; Manual = you choose from the server list.
  Widget _modeToggle() {
    return SizedBox(
      width: 300,
      child: SegmentedButton<bool>(
        showSelectedIcon: false,
        segments: [
          ButtonSegment(value: true, icon: const Icon(Icons.auto_awesome_rounded, size: 18), label: Text(tr('mode_auto'))),
          ButtonSegment(value: false, icon: const Icon(Icons.touch_app_rounded, size: 18), label: Text(tr('mode_manual'))),
        ],
        selected: {store.autoSelect},
        onSelectionChanged: (v) async {
          HapticFeedback.selectionClick();
          final wasManual = !store.autoSelect;
          store.autoSelect = v.first;
          await store.save();
          if (mounted) setState(() {});
          if (!v.first) {
            _goTab(1); // manual: pick the server yourself
            return;
          }
          if (wasManual && (running || starting) && !preparing) {
            // automatic needs a fresh choice: disconnect, test, connect to the best one
            await Core.stop();
            for (var i = 0; i < 25; i++) {
              if ((await Core.status()) == 'stopped') break;
              await Future.delayed(const Duration(milliseconds: 150));
            }
            status = 'stopped';
            if (mounted) {
              setState(() {});
              await _toggle();
            }
          }
        },
      ),
    );
  }

  void _linksSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Pal.dialog,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('sub_links'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: Pal.t1)),
              const SizedBox(height: 12),
              if (store.subs.isEmpty)
                Padding(padding: const EdgeInsets.all(12), child: Text(tr('no_links'), style: TextStyle(color: Pal.t3))),
              for (final url in List<String>.from(store.subs))
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.fromLTRB(12, 10, 6, 4),
                  decoration: BoxDecoration(
                    color: Pal.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Pal.cardBorder),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: SelectableText(url, maxLines: 3, style: TextStyle(fontSize: 13, color: Pal.t2)),
                    ),
                    Row(children: [
                      TextButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: url));
                          _toast(tr('copied'));
                        },
                        icon: const Icon(Icons.copy_rounded, size: 18),
                        label: Text(tr('copy')),
                      ),
                      TextButton.icon(
                        onPressed: () => Core.share(url),
                        icon: const Icon(Icons.share_rounded, size: 18),
                        label: Text(tr('share')),
                      ),
                      TextButton.icon(
                        onPressed: () => showQrDialog(context, tr('sub_links'), url),
                        icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                        label: const Text('QR'),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: tr('delete'),
                        onPressed: () async {
                          store.subs.remove(url);
          store.subMeta.remove(url);
                          store.nodes.removeWhere((n) => n.src == 'sub');
                          if (store.selected >= store.nodes.length) store.selected = 0;
                          await store.save();
                          set(() {});
                          if (mounted) setState(() {});
                          if (store.subs.isNotEmpty) _refreshSubs(silent: true);
                        },
                        icon: Icon(Icons.delete_outline_rounded, color: Pal.red),
                      ),
                    ]),
                  ]),
                ),
            ]),
          ),
        ),
      ),
    );
  }

  // ---------- UI ----------

  String _fmtDur(Duration d) {
    final h = d.inHours;
    return '${two(h)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
  }

  Future<void> _pasteAdd() async {
    final d = await Clipboard.getData('text/plain');
    final t = d?.text?.trim() ?? '';
    if (t.isEmpty) {
      _toast(tr('error'));
      return;
    }
    store.lastClip = t;
    _addText(t);
  }

  void _addSheet() {
    final c = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Pal.dialog,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('add_config'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: Pal.t1)),
              const SizedBox(height: 12),
              TextField(
                controller: c,
                maxLines: 5,
                minLines: 3,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  hintText: tr('add_hint'),
                  filled: true,
                  fillColor: Pal.card,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                ),
              ),
              const SizedBox(height: 12),
              Row(children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    final d = await Clipboard.getData('text/plain');
                    if (d?.text != null) c.text = d!.text!;
                  },
                  icon: const Icon(Icons.content_paste_rounded, size: 18),
                  label: Text(tr('paste')),
                ),
                if (!isDesktop) ...[
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _scanQr();
                    },
                    icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                    label: Text(tr('scan_qr')),
                  ),
                ],
                const Spacer(),
                FilledButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _addText(c.text);
                  },
                  icon: const Icon(Icons.add_rounded),
                  label: Text(tr('add')),
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void> _scanQr() async {
    final v = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => const ScanPage()));
    if (v != null && v.isNotEmpty) _addText(v);
  }

  void _goTab(int i) {
    if (i == tab) return;
    HapticFeedback.selectionClick();
    final prev = tab;
    setState(() => tab = i);
    if (prev == 3) _markAllRead(); // everything shown in the inbox counts as read once you leave it
    if (prev == 4) _maybeRefresh();
  }

  @override
  Widget build(BuildContext context) {
    return Tr((context) {
      return Scaffold(
        body: Backdrop(
          child: SafeArea(
            bottom: false,
            child: !ready
                ? const Center(child: CircularProgressIndicator())
                : Stack(children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 260),
                      transitionBuilder: (child, anim) => FadeTransition(
                        opacity: anim,
                        child: ScaleTransition(scale: Tween<double>(begin: 0.96, end: 1.0).animate(anim), child: child),
                      ),
                      child: KeyedSubtree(key: ValueKey(tab), child: _tabBody()),
                    ),
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 10 + MediaQuery.of(context).padding.bottom,
                      child: _navBar(),
                    ),
                    // connect / disconnect from any page
                    if (tab != 0)
                      Positioned(
                        left: 22,
                        bottom: 88 + MediaQuery.of(context).padding.bottom,
                        child: _floatPower(),
                      ),
                  ]),
          ),
        ),
      );
    });
  }

  Widget _tabBody() {
    switch (tab) {
      case 1:
        return _tabServers();
      case 2:
        return AppsPage(store: store, embedded: true, onChanged: () {
          if (mounted) setState(() {});
        });
      case 3:
        return InboxPage(store: store, embedded: true, onChanged: () {
          if (mounted) setState(() {});
        });
      case 4:
        return SettingsPage(store: store, embedded: true);
      default:
        return _tabHome();
    }
  }

  /// Floating glass tab bar (like Telegram): a highlight capsule slides to the chosen tab.
  Widget _navBar() {
    final items = <(IconData, String)>[
      (Icons.shield_rounded, tr('tab_home')),
      (Icons.public_rounded, tr('tab_servers')),
      (Icons.apps_rounded, tr('tab_apps')),
      (Icons.notifications_rounded, tr('tab_inbox')),
      (Icons.settings_rounded, tr('tab_settings')),
    ];
    final unread = _unread;
    final vis = <int>[for (var i = 0; i < items.length; i++) i];
    final n = vis.length;
    final pos = vis.indexOf(tab).clamp(0, n - 1);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(32),
        boxShadow: [BoxShadow(color: Pal.shadow, blurRadius: 24, offset: const Offset(0, 8))],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(32),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
          child: Container(
            height: 68,
            decoration: BoxDecoration(
              color: Pal.navBg,
              borderRadius: BorderRadius.circular(32),
              border: Border.all(color: Pal.cardBorder),
            ),
            child: Stack(children: [
              AnimatedAlign(
                duration: const Duration(milliseconds: 320),
                curve: Curves.easeOutCubic,
                alignment: AlignmentDirectional(-1 + 2 * pos / (n - 1), 0),
                child: FractionallySizedBox(
                  widthFactor: 1 / n,
                  heightFactor: 1,
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Container(
                      decoration: BoxDecoration(
                        color: Pal.accent.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(26),
                      ),
                    ),
                  ),
                ),
              ),
              Row(children: [
                for (final i in vis)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _goTab(i),
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        AnimatedScale(
                          scale: i == tab ? 1.18 : 1.0,
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutBack,
                          child: Badge(
                            isLabelVisible: (i == 3 && unread > 0) || (i == 2 && store.perAppMode != 'all'),
                            label: i == 3 ? Text('$unread') : null,
                            smallSize: 9,
                            child: Icon(items[i].$1, size: 24, color: i == tab ? Pal.accent : Pal.t3),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          items[i].$2,
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: i == tab ? FontWeight.w800 : FontWeight.w500,
                            color: i == tab ? Pal.accent : Pal.t3,
                          ),
                        ),
                      ]),
                    ),
                  ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  // ----- tab 0: home -----

  Widget _tabHome() {
    final label = phase == 'updating'
        ? tr('updating_sub')
        : phase == 'testing'
            ? tr('auto_testing')
            : phase == 'switching'
                ? tr('switching')
                : running
                    ? tr('connected')
                    : starting
                        ? tr('connecting')
                        : tr('tap_connect');
    final busyPhase = phase.isNotEmpty;
    final labelColor = running ? Pal.green : (starting || busyPhase ? Pal.orange : Pal.t2);
    return Column(children: [
      _topBar(),
      if (_warnVisible) _warnBanner(),
      if (updCand != null) _updBanner(),
      if (annCand != null) _annBanner(),
      if (clipCand != null) _clipBanner(),
      Expanded(
        child: LayoutBuilder(
          builder: (context, c) => SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 100),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: math.max(0.0, c.maxHeight - 100)),
              child: Center(child: _hero(label, labelColor, busyPhase)),
            ),
          ),
        ),
      ),
    ]);
  }

  Widget _hero(String label, Color labelColor, bool busyPhase) {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        width: 200,
        height: 200,
        child: FittedBox(
          child: PowerButton(
            on: running,
            loading: starting || busyPhase,
            onTap: () {
              HapticFeedback.mediumImpact();
              _toggle();
            },
          ),
        ),
      ),
      const SizedBox(height: 6),
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 250),
        child: Text(label,
            key: ValueKey(label),
            style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800, color: labelColor)),
      ),
      if (running && connectedAt != null)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Text(
              _fmtDur(DateTime.now().difference(connectedAt!)),
              style: TextStyle(fontSize: 15, color: Pal.t3, fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ),
        ),
      const SizedBox(height: 12),
      _modeToggle(),
      _netChip(),
      _smartChip(),
      const SizedBox(height: 12),
      if (running) _speedCard(),
      if (running) const SizedBox(height: 10),
      _serverCard(),
      if (store.info != null) const SizedBox(height: 10),
      if (store.info != null) _usageCard(),
      if (store.info == null && store.subs.isNotEmpty) ...[
        const SizedBox(height: 10),
        _usageMissing(),
      ],
      if (_xrayVer.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text('Xray-core $_xrayVer', textDirection: TextDirection.ltr, style: TextStyle(fontSize: 11.5, color: Pal.t4)),
        ),
    ]);
  }

  Widget _topBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 0),
      child: Row(children: [
        const Logo(size: 34),
        const SizedBox(width: 10),
        Text(kAppName, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: Pal.t1)),
        const Spacer(),
        IconButton(
          tooltip: tr('theme'),
          onPressed: () => saveTheme(Pal.dark ? 'light' : 'dark'),
          icon: Icon(Pal.dark ? Icons.light_mode_rounded : Icons.dark_mode_rounded, size: 24),
        ),
      ]),
    );
  }

  Widget _clipBanner() => _banner(
        icon: Icons.content_paste_go_rounded,
        text: tr('clip_found'),
        action: tr('add'),
        onAction: () async {
          final t = clipCand!;
          store.lastClip = t;
          setState(() => clipCand = null);
          await store.save();
          _addText(t);
        },
        onClose: () async {
          store.lastClip = clipCand!;
          setState(() => clipCand = null);
          await store.save();
        },
      );

  Widget _updBanner() => _banner(
        icon: Icons.system_update_rounded,
        text: '${tr('update_available')}  (${updCand!.tag})',
        action: tr('update_now'),
        onAction: () async {
          final u = updCand;
          setState(() => updCand = null);
          await Navigator.push(context, MaterialPageRoute(builder: (_) => UpdatePage(info: u)));
        },
        onClose: () => setState(() => updCand = null),
      );

  Widget _serverCard() {
    Node? n;
    if (store.nodes.isNotEmpty && store.selected < store.nodes.length) n = store.nodes[store.selected];
    final d = n?.delay;
    return SizedBox(
      width: 300,
      child: GestureDetector(
        onTap: () => _goTab(1),
        child: Glass(
          radius: 22,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: n == null
              ? Row(children: [
                  Icon(Icons.add_circle_outline_rounded, color: Pal.cyan),
                  const SizedBox(width: 10),
                  Expanded(child: Text(tr('no_servers'), style: TextStyle(color: Pal.t2))),
                  Icon(Icons.chevron_right_rounded, color: Pal.t3),
                ])
              : Row(children: [
                  Container(
                    width: 42,
                    height: 42,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: Pal.card, borderRadius: BorderRadius.circular(12)),
                    child: FlagIcon(n.countryCode, size: 30),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(n.name,
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700, color: Pal.t1)),
                      Text(n.subtitle,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: Pal.t4)),
                    ]),
                  ),
                  if (d != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                      decoration: BoxDecoration(color: pingColor(d).withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text('${d}ms', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: pingColor(d))),
                      ),
                    ),
                  Icon(Icons.chevron_right_rounded, color: Pal.t3),
                ]),
        ),
      ),
    );
  }

  Widget _usageMissing() {
    return SizedBox(
      width: 300,
      child: Glass(
        radius: 22,
        padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
        child: Row(children: [
          Icon(Icons.data_usage_rounded, size: 18, color: Pal.t3),
          const SizedBox(width: 8),
          Expanded(child: Text(tr('usage_unknown'), style: TextStyle(fontSize: 12.5, height: 1.4, color: Pal.t3))),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.refresh_rounded, color: Pal.cyan),
            onPressed: () => _refreshSubs(),
          ),
        ]),
      ),
    );
  }

  Widget _usageCard() {
    final i = store.info!;
    final total = i.total;
    final exp = i.expire > 0 ? fmtDate(DateTime.fromMillisecondsSinceEpoch(i.expire * 1000)) : null;
    return SizedBox(
      width: 300,
      child: Glass(
        radius: 22,
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.data_usage_rounded, size: 18, color: Pal.accent),
            const SizedBox(width: 6),
            Expanded(child: Text(tr('data_usage'), style: TextStyle(fontSize: 13, color: Pal.t3))),
            if (exp != null) Text('${tr('expires')}: $exp', style: TextStyle(fontSize: 12, color: Pal.t3)),
          ]),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              minHeight: 8,
              value: total > 0 ? (i.used / total).clamp(0.0, 1.0) : 0.0,
              backgroundColor: Pal.card,
              color: Pal.accent,
            ),
          ),
          const SizedBox(height: 6),
          Directionality(
            textDirection: TextDirection.ltr,
            child: Text('${fmtBytes(i.used)} / ${total > 0 ? fmtBytes(total) : '∞'}',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: Pal.t1)),
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton.icon(
              onPressed: _contactSupport,
              icon: const Icon(Icons.support_agent_rounded, size: 18),
              label: Text(tr('warn_charge')),
            ),
          ),
        ]),
      ),
    );
  }

  // ----- tab 1: servers / subscription -----

  Widget _tabServers() {
    // one section per subscription, then the configs added by hand
    final sections = <(String, String?, List<int>)>[];
    final firstSub = store.subs.isEmpty ? null : store.subs.first;
    for (final url in store.subs) {
      final idx = <int>[
        for (var i = 0; i < store.nodes.length; i++)
          if (store.nodes[i].src == 'sub' && (store.nodes[i].subUrl == url || (store.nodes[i].subUrl == null && url == firstSub))) i
      ];
      final t = store.titleFor(url);
      final base = t.isEmpty ? tr('subscription') : t;
      final same = store.subs.where((u) => (store.titleFor(u).isEmpty ? tr('subscription') : store.titleFor(u)) == base).length > 1;
      sections.add((same ? '$base · ${sections.length + 1}' : base, url, idx));
    }
    final custom = <int>[
      for (var i = 0; i < store.nodes.length; i++)
        if (store.nodes[i].src == 'manual') i
    ];
    if (custom.isNotEmpty) sections.add((tr('custom_configs'), null, custom));
    final items = <Widget>[];
    for (final sec in sections) {
      final key = sec.$2 ?? '__custom__';
      final folded = store.collapsed.contains(key);
      items.add(_sectionHeader(sec.$1, sec.$2, sec.$3.length, collapsed: folded, onTap: () async {
        setState(() {
          if (!store.collapsed.add(key)) store.collapsed.remove(key);
        });
        await store.save();
      }));
      if (!folded) items.add(_animatedNodes(sec.$3));
    }
    return RefreshIndicator(
      onRefresh: () => _refreshSubs(),
      child: CustomScrollView(physics: const AlwaysScrollableScrollPhysics(), slivers: [
        SliverToBoxAdapter(
          child: Column(children: [
            const SizedBox(height: 10),
            _sheetHeader(),
            if (busy) const LinearProgressIndicator(minHeight: 2),
          ]),
        ),
        if (store.nodes.isEmpty)
          SliverToBoxAdapter(child: _emptyState())
        else
          SliverList(delegate: SliverChildListDelegate(items)),
        const SliverToBoxAdapter(child: SizedBox(height: 110)),
      ]),
    );
  }

  /// Cards sit at fixed slots, so when the order changes they slide to their new place.
  Widget _animatedNodes(List<int> idx) {
    final order = [...idx];
    if (_liveSort) order.sort(_byDelay);
    const rowH = 54.0;
    return SizedBox(
      height: order.length * rowH,
      child: Stack(children: [
        for (var r = 0; r < order.length; r++)
          AnimatedPositioned(
            key: ValueKey('${store.nodes[order[r]].key}#${order[r]}'),
            duration: const Duration(milliseconds: 500),
            curve: Curves.easeOutCubic,
            top: r * rowH,
            left: 0,
            right: 0,
            height: rowH,
            child: _nodeCard(order[r]),
          ),
      ]),
    );
  }

  bool _isOurSub(String url) => (Uri.tryParse(url)?.host.toLowerCase() ?? '').startsWith('dastras');

  Widget _sectionHeader(String title, String? url, int count, {bool collapsed = false, VoidCallback? onTap}) {
    final info = url == null ? null : store.infoFor(url);
    final total = info?.total ?? 0;
    final exp = (info != null && info.expire > 0) ? fmtDate(DateTime.fromMillisecondsSinceEpoch(info.expire * 1000)) : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Row(children: [
          Icon(url == null ? Icons.tune_rounded : Icons.cloud_rounded, size: 18, color: Pal.cyan),
          const SizedBox(width: 8),
          Expanded(
            child: Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Pal.t1)),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(color: Pal.card, borderRadius: BorderRadius.circular(10), border: Border.all(color: Pal.cardBorder)),
            child: Text('$count', style: TextStyle(fontSize: 12.5, color: Pal.t2)),
          ),
          const SizedBox(width: 6),
          Icon(collapsed ? Icons.expand_more_rounded : Icons.expand_less_rounded, color: Pal.t3),
        ])),
        if (url != null && _isOurSub(url) && !store.tipHidden)
          Container(
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 4, 8),
            decoration: BoxDecoration(
              color: Pal.accent.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Pal.cardBorder),
            ),
            child: Row(children: [
              Icon(Icons.lightbulb_outline_rounded, size: 18, color: Pal.orange),
              const SizedBox(width: 8),
              Expanded(child: Text(tr('server_tip'), style: TextStyle(fontSize: 12.5, height: 1.4, color: Pal.t2))),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () async {
                  store.tipHidden = true;
                  await store.save();
                  if (mounted) setState(() {});
                },
              ),
            ]),
          ),
        if (info != null) ...[
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              minHeight: 6,
              value: total > 0 ? (info.used / total).clamp(0.0, 1.0) : 0.0,
              backgroundColor: Pal.card,
              color: Pal.accent,
            ),
          ),
          const SizedBox(height: 4),
          Directionality(
            textDirection: TextDirection.ltr,
            child: Row(children: [
              Text('${fmtBytes(info.used)} / ${total > 0 ? fmtBytes(total) : '∞'}', style: TextStyle(fontSize: 12.5, color: Pal.t2)),
              const Spacer(),
              if (exp != null) Text('${tr('expires')}: $exp', style: TextStyle(fontSize: 12.5, color: Pal.t3)),
            ]),
          ),
        ],
      ]),
    );
  }

  Widget _banner({required IconData icon, required String text, required String action, required VoidCallback onAction, required VoidCallback onClose, Color? tint}) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      decoration: BoxDecoration(
        color: (tint ?? Pal.accent).withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Pal.cardBorder),
      ),
      child: Row(children: [
        Icon(icon, color: tint ?? Pal.cyan),
        const SizedBox(width: 10),
        Expanded(
          child: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14.5, color: Pal.t1)),
        ),
        TextButton(onPressed: onAction, child: Text(action)),
        IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.close_rounded, size: 20), onPressed: onClose),
      ]),
    );
  }

  Widget _annBanner() {
    final a = annCand!;
    return _banner(
      icon: Icons.campaign_rounded,
      text: a.title.isEmpty ? tr('new_message') : a.title,
      action: tr('view'),
      onAction: () {
        setState(() => annCand = null);
        _goTab(3);
      },
      onClose: _markAllRead,
    );
  }

  Widget _speedCard() {
    Widget item(IconData ic, Color c, String txt) => Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(ic, size: 20, color: c),
          const SizedBox(width: 4),
          Text(txt,
              style: TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w700, color: Pal.t1, fontFeatures: const [FontFeature.tabularFigures()])),
        ]);
    return SizedBox(
      width: 300,
      child: Glass(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              item(Icons.arrow_downward_rounded, Pal.green, fmtRate(traffic.down)),
              item(Icons.arrow_upward_rounded, Pal.cyan, fmtRate(traffic.up)),
            ]),
            const SizedBox(height: 6),
            SizedBox(height: 40, width: double.infinity, child: Sparkline(downHist, Pal.green)),
            const SizedBox(height: 2),
            Text('${tr('session')}: ${fmtBytes(traffic.totDown + traffic.totUp)}',
                style: TextStyle(fontSize: 12.5, color: Pal.t3)),
          ]),
        ),
      ),
    );
  }

  Widget _emptyState() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 16, 28, 8),
      child: Column(children: [
        Container(
          width: 76,
          height: 76,
          decoration: BoxDecoration(shape: BoxShape.circle, color: Pal.accent.withValues(alpha: 0.12)),
          child: Icon(Icons.cloud_download_rounded, size: 36, color: Pal.accent),
        ),
        const SizedBox(height: 14),
        Text(tr('no_config'), textAlign: TextAlign.center, style: TextStyle(color: Pal.t3, height: 1.5)),
        const SizedBox(height: 16),
        FilledButton.icon(onPressed: _addSheet, icon: const Icon(Icons.add_rounded), label: Text(tr('add_config'))),
        const SizedBox(height: 4),
        if (!isDesktop)
          TextButton.icon(
            onPressed: _scanQr,
            icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
            label: Text(tr('scan_qr')),
          ),
        TextButton.icon(
          onPressed: _pasteAdd,
          icon: const Icon(Icons.content_paste_rounded, size: 18),
          label: Text(tr('paste_add')),
        ),
      ]),
    );
  }

  Widget _sheetHeader() {
    final upd = store.updatedMs == 0 ? null : DateTime.fromMillisecondsSinceEpoch(store.updatedMs);
    final title = tr('tab_servers');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 4, 2),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: Pal.t1)),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                    color: Pal.card, borderRadius: BorderRadius.circular(10), border: Border.all(color: Pal.cardBorder)),
                child: Text('${store.nodes.length}', style: TextStyle(fontSize: 12.5, color: Pal.t2)),
              ),
            ]),
            if (upd != null)
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(formatDateTime(upd),
                    style: TextStyle(fontSize: 12, color: Pal.t4)),
              ),
          ]),
        ),
        IconButton(tooltip: tr('add_config'), onPressed: _addSheet, icon: Icon(Icons.add_circle_outline_rounded, color: Pal.cyan)),
        IconButton(
          tooltip: tr('update_sub'),
          onPressed: busy ? null : () => _refreshSubs(),
          icon: Icon(Icons.sync_rounded, color: Pal.cyan),
        ),
        IconButton(
          tooltip: tr('test_ping'),
          onPressed: busy ? null : _ping,
          icon: Icon(Icons.speed_rounded, color: Pal.cyan),
        ),
        PopupMenuButton<String>(
          icon: Icon(Icons.more_horiz_rounded, color: Pal.cyan),
          onSelected: (v) async {
            if (v == 'links') {
              _linksSheet();
            } else if (v == 'clear') {
              store.nodes = [];
              store.subs = [];
              store.selected = 0;
              store.subTitle = '';
              store.updatedMs = 0;
              await store.save();
              if (mounted) setState(() {});
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(value: 'links', child: Text(tr('sub_links'))),
            PopupMenuItem(value: 'clear', child: Text(tr('delete_all'))),
          ],
        ),
      ]),
    );
  }

  Widget _infoBar() {
    final i = store.info;
    if (i == null) return const SizedBox(height: 6);
    final used = i.used;
    final total = i.total;
    final exp = i.expire > 0 ? fmtDate(DateTime.fromMillisecondsSinceEpoch(i.expire * 1000)) : null;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: Pal.accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Pal.cardBorder),
      ),
      child: Row(children: [
        Icon(Icons.data_usage_rounded, color: Pal.accent, size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Stack(alignment: Alignment.center, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: LinearProgressIndicator(
                minHeight: 22,
                value: total > 0 ? (used / total).clamp(0.0, 1.0) : 0.0,
                backgroundColor: Pal.card,
                color: Pal.accent.withValues(alpha: 0.4),
              ),
            ),
            Directionality(
              textDirection: TextDirection.ltr,
              child: Text('${fmtBytes(used)} / ${total > 0 ? fmtBytes(total) : '∞'}',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Pal.t1)),
            ),
          ]),
        ),
        if (exp != null) ...[
          const SizedBox(width: 10),
          Text('${tr('expires')}: $exp', style: TextStyle(fontSize: 12.5, color: Pal.t2)),
        ],
        IconButton(
          visualDensity: VisualDensity.compact,
          onPressed: () => openTelegram(kChannelUser),
          icon: Icon(Icons.send_rounded, color: Pal.cyan, size: 22),
        ),
      ]),
    );
  }

  Widget _nodeCard(int i) {
    final n = store.nodes[i];
    final sel = i == store.selected;
    final d = n.delay;
    final pingText = n.isInfo ? '' : (d != null ? '${d}ms' : (n.tested ? 'n/a' : ''));
    final pc = pingColor(d);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 2, 12, 2),
      decoration: BoxDecoration(
        color: sel ? Pal.accent.withValues(alpha: 0.14) : Pal.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: sel ? Pal.accent.withValues(alpha: 0.8) : Pal.cardBorder, width: sel ? 1.4 : 1),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _select(i),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 5, 0, 5),
            child: Row(children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: Pal.card, borderRadius: BorderRadius.circular(10)),
                child: FlagIcon(n.countryCode, size: 24),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    if (sel && running)
                      Container(
                        width: 8,
                        height: 8,
                        margin: const EdgeInsetsDirectional.only(end: 6),
                        decoration: BoxDecoration(color: Pal.green, shape: BoxShape.circle),
                      ),
                    Flexible(
                      child: Text(n.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: Pal.t1)),
                    ),
                    if (store.autoSelect && !n.isInfo && _smartPool.any((o) => identical(o, n.ob)))
                      Container(
                        margin: const EdgeInsetsDirectional.only(start: 6),
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(color: Pal.accent.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(8)),
                        child: Text(tr('standby_tag'), style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: Pal.accent)),
                      ),
                  ]),
                  Text(n.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5, color: Pal.t4)),
                ]),
              ),
              if (pingText.isEmpty && _liveSort && !n.tested && !n.isInfo)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                ),
              if (pingText.isNotEmpty)
                SizedBox(
                  width: 58,
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text(pingText, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: pc)),
                  ),
                ),
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                onPressed: () => _nodeDetails(i),
                icon: Icon(Icons.more_vert_rounded, color: Pal.t4, size: 18),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

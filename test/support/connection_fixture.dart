import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:love_app/models/connection.dart';
import 'package:love_app/models/connections_manager.dart';
import 'package:love_app/models/pair_data.dart';
import 'package:love_app/screens/connect_partner_screen.dart';
import 'package:love_app/screens/connect_partner_screen/connected_view.dart';
import 'package:love_app/services/locale_service.dart';
import 'package:love_app/services/avatar_frames.dart';
import 'package:love_app/screens/home/home_header.dart';
import 'package:love_app/screens/home/home_bottom_nav.dart';
import 'package:love_app/theme/app_palettes.dart';
import 'package:love_app/theme/app_theme.dart';
import 'package:love_app/theme/profile_theme.dart';

import 'mobile_preview.dart';

Connection _group(String id, String name) => Connection(
  id: id,
  isPaired: true,
  pairId: id,
  partnerName: name,
  members: [GroupMember(uid: 'member-$id', name: name)],
);

class FixtureLinks extends ConnectionsManager {
  FixtureLinks(String name)
    : connections = [
        Connection(id: 'solo', isSolo: true),
        _group('first', name),
        _group('second', 'Кирилл'),
      ];
  @override
  final List<Connection> connections;
  @override
  int activeConnectionIndex = 1;
  @override
  bool get isSoloMode => activeConnectionIndex == 0;
  @override
  Connection get activeConnection => connections[activeConnectionIndex];
  @override
  Future<void> switchToConnection(int index) async {
    activeConnectionIndex = index;
    notifyListeners();
  }

  @override
  Future<void> switchToSolo() => switchToConnection(0);
  int removals = 0;
  @override
  Future<bool> removeConnection(String connectionId) async {
    removals++;
    return false;
  }
}

class FixturePair extends PairData {
  FixturePair(String name) : manager = FixtureLinks(name) {
    manager.addListener(notifyListeners);
  }
  @override
  final FixtureLinks manager;
  @override
  bool get isPaired => manager.activeConnection.isPaired;
  @override
  String get partnerName => manager.activeConnection.partnerName;
  @override
  String get pairId => manager.activeConnection.pairId;
  @override
  List<GroupMember> get partners => manager.activeConnection.members;
  @override
  String get relationshipLabel =>
      LocaleService.instance.language == AppLanguage.ru ? 'Вместе' : 'Together';
  @override
  DateTime get startDate => DateUtils.addDaysToDate(DateTime.now(), -342);
  @override
  DateTime get anniversaryDate => startDate;
  final names = <String, String>{};
  @override
  Future<void> setNickname(String uid, String nickname) async {
    names[uid] = nickname;
    await super.setNickname(uid, nickname);
  }

  @override
  Future<void> clearNickname(String uid) async {
    names.remove(uid);
    await super.clearNickname(uid);
  }

  final edits = <String>[];
  @override
  void setRelationshipType(
    RelationshipType type, {
    String label = '',
    String emoji = '',
  }) {
    edits.add(pairId);
  }

  @override
  String displayNameOf(GroupMember member) => names[member.uid] ?? member.name;
  Completer<bool>? response;
  int disconnects = 0;
  @override
  Future<bool> unpair() async {
    disconnects++;
    return await response?.future ?? false;
  }

  InviteCodeState codeState = InviteCodeState.ready;
  String code = 'AB23XY';
  String? nextCode;
  bool offline = false;
  final accepts = <String>[];
  int regenerations = 0;
  int checks = 0;
  @override
  String get inviteCode => code;
  @override
  String get shareableInviteCode =>
      codeState == InviteCodeState.ready ? code : '';
  @override
  InviteCodeState get inviteCodeState => codeState;
  @override
  Future<void> ensureInviteCodeIsReal() async {
    checks++;
    if (!offline) codeState = InviteCodeState.ready;
  }

  @override
  Future<void> regenerateCode() async {
    regenerations++;
    if (!offline && nextCode != null) {
      code = nextCode!;
      codeState = InviteCodeState.ready;
      notifyListeners();
    }
  }

  String? failure;
  bool throwOnAccept = false;
  bool waiting = false;
  int polls = 0;
  Completer<String>? claim;
  @override
  String? get lastAcceptMessage => failure;
  @override
  bool get awaitingApproval => waiting;
  @override
  Future<String> checkWaitingClaim() async {
    polls++;
    return await claim?.future ?? 'pending';
  }

  @override
  Future<bool> acceptCode(String code) async {
    accepts.add(code);
    if (throwOnAccept) throw StateError('offline');
    if (code == 'TEST2345') {
      waiting = true;
      manager.lastAcceptWaitingCode = code;
      notifyListeners();
    }
    return await response?.future ?? false;
  }
}

class FixtureSignals extends ConnectionSignals {
  final watched = <String>[];
  final secondPresence = StreamController<bool>.broadcast();
  final secondUnread = StreamController<bool>.broadcast();
  @override
  Stream<bool> online(String uid) {
    watched.add(uid);
    return uid == 'member-first' ? Stream.value(true) : secondPresence.stream;
  }

  @override
  Stream<bool> unread(String groupId) {
    watched.add(groupId);
    return groupId == 'first' ? Stream.value(true) : secondUnread.stream;
  }

  @override
  Stream<String?> badge(String uid) {
    watched.add('badge-$uid');
    return const Stream.empty();
  }
}

class ConnectionFixture {
  ConnectionFixture(
    this.tester, {
    String name = 'Маша',
    Size size = const Size(390, 844),
    double scale = 1,
    bool dark = false,
  }) : pair = FixturePair(name),
       preview = MobilePreview(tester, size: size, scale: scale),
       t = buildAppTheme(
         kPalettes[7],
         dark ? Brightness.dark : Brightness.light,
       );
  final WidgetTester tester;
  final FixturePair pair;
  final MobilePreview preview;
  final AppTheme t;
  final signals = FixtureSignals();
  final opened = <String>[];

  Future<void> show({
    bool wishes = true,
    bool settle = true,
    bool shell = false,
  }) async {
    if (shell) {
      for (final m in pair.partners) {
        AvatarFrames.instance.debugPut(m.uid, null);
      }
      tester.view.padding = const FakeViewPadding(top: 48, bottom: 40);
      tester.view.viewPadding = const FakeViewPadding(top: 48, bottom: 40);
    }
    final screen = ConnectPartnerScreen(
      pairData: pair,
      theme: t,
      signals: signals,
      onMissYou: () => opened.add('miss'),
      onTouch: () => opened.add('touch'),
      onWishes: wishes ? () => opened.add('wishes') : null,
    );
    await tester.pumpWidget(
      preview.app(
        theme: ProfileTheme.themeFor(t),
        home: Scaffold(
          body: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: t.bgGradient,
              ),
            ),
            child: shell
                ? Stack(
                    children: [
                      SafeArea(
                        bottom: false,
                        child: Column(
                          children: [
                            HomeHeader(
                              theme: t,
                              isPaired: pair.isPaired,
                              myAvatarUrl: '',
                              myDisplayName: 'Дима',
                              partners: pair.partners,
                              myMood: const MemberMood(),
                              moodOf: (_) => const MemberMood(),
                              statusBadgeText: pair.relationshipLabel,
                              statusBadgeEmoji: '❤️',
                              // Empty group for the shell alone, so it never subscribes to a real count.
                              pairId: '',
                              onRelationshipTap: () {},
                              onOpenTab: (_) {},
                            ),
                            Expanded(child: screen),
                          ],
                        ),
                      ),
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: HomeBottomNav(
                          selectedIndex: 2,
                          theme: t,
                          isPaired: pair.isPaired,
                          onTap: (_) {},
                          onCreatePin: () {},
                          onChat: () {},
                        ),
                      ),
                    ],
                  )
                : screen,
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  Future<void> tap(Finder item) async {
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
  }

  Future<void> capture(String id) => preview.capture(tester, 'connection-$id');
}

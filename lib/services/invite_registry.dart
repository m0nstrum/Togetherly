import 'dart:async';
import 'dart:math';

import 'package:pocketbase/pocketbase.dart';

import '../models/invite_code_state.dart';
import 'device_session.dart';

/// Свою ссылку показывает владелец, а принять чужую можно только через
/// серверный маршрут. Проверка перед вставкой не видит чужие коды по ACL.
/// На обычном пути делаем один запрос, уникальность обеспечивает индекс.
class InviteRegistry {
  InviteRegistry(
    this.client,
    this.owner, {
    String Function()? next,
    this.stillCurrent,
  }) : _next = next ?? _randomCode;

  final PocketBase client;
  final String? Function() owner;
  final String Function() _next;
  final bool Function()? stillCurrent;
  static const _deadline = Duration(seconds: 10);
  static const _letters = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  static String _randomCode() {
    final random = Random.secure();
    return List.generate(
      6,
      (_) => _letters[random.nextInt(_letters.length)],
    ).join();
  }

  bool _active(String uid) {
    final pb = client;
    return uid.isNotEmpty &&
        owner() == uid &&
        (stillCurrent?.call() ?? true) &&
        (pb.authStore.isValid || (pb is DevicePocketBase && pb.remembered));
  }

  // Только пустой список — достоверный ответ «нет кода». HTTP 404 от
  // маршрута или временного шлюза не основание отбрасывать рабочую ссылку.
  Future<RecordModel?> _read(String code, String uid) async {
    try {
      return await _query(code);
    } on ClientException catch (error) {
      if (error.statusCode != 401 || !_active(uid)) rethrow;
      // DevicePocketBase при 401 сам обновляет вход. Повторяем только
      // этот безопасный запрос владельца и только при той же сессии.
      await client.refreshSession(after401: true);
      if (!_active(uid) || !client.authStore.isValid) rethrow;
      return _query(code);
    }
  }

  Future<RecordModel?> _query(String code) async {
    final result = await client
        .collection('invite_codes')
        .getList(
          perPage: 1,
          skipTotal: true,
          filter: client.filter('code = {:c}', {'c': code}),
        )
        .timeout(_deadline);
    final row = result.items.firstOrNull;
    if (row != null && (row.id.isEmpty || row.getStringValue('code') != code)) {
      throw const FormatException('Invalid invite result');
    }
    return row;
  }

  Future<RecordModel?> _lookup(String code, String uid) async {
    if (code.isEmpty || !_active(uid)) return null;
    try {
      final result = await _read(code, uid);
      if (!_active(uid) || result?.getStringValue('owner_uid') != uid) {
        return null;
      }
      return result;
    } catch (_) {
      return null;
    }
  }

  /// null означает, что владелец ещё неизвестен. Сохранённое устройство с
  /// истёкшим JWT восстановит его автоматически перед первым запросом.
  Future<bool?> isMine(
    String code, {
    required String ownerUid,
    String? groupId,
  }) async {
    if (code.isEmpty || !_active(ownerUid)) return null;
    try {
      final row = await _read(code, ownerUid);
      // Для гостя owner-only список тоже пуст.
      if (!_active(ownerUid) || !client.authStore.isValid) return null;
      if (row != null && row.getStringValue('owner_uid') == ownerUid) {
        final group = row.getStringValue('group_id');
        if (groupId != null && groupId != group) return false;
        ConfirmedInviteCodes.confirm(code, ownerUid: ownerUid, groupId: group);
        return true;
      }
    } catch (_) {
      return null;
    }
    ConfirmedInviteCodes.forget(code);
    return false;
  }

  Future<void> delete(String code) async {
    final uid = owner() ?? '';
    if (code.isEmpty || !_active(uid)) return;
    try {
      final rec = await _read(code, uid);
      if (rec == null ||
          !_active(uid) ||
          rec.getStringValue('owner_uid') != uid) {
        return;
      }
      await client.collection('invite_codes').delete(rec.id).timeout(_deadline);
    } catch (_) {
      // Повторная очистка и одновременное удаление с другого устройства.
    }
    if (_active(uid)) ConfirmedInviteCodes.forget(code);
  }

  static bool _collision(ClientException error) {
    final data = error.response['data'];
    final code = data is Map ? data['code'] : null;
    return (error.statusCode == 409 || error.statusCode == 400) &&
        code is Map &&
        code['code'] == 'validation_not_unique';
  }

  Future<String> create({
    required String ownerUid,
    String? groupId,
    String? oldCode,
  }) async {
    final group = groupId ?? '';
    if (!_active(ownerUid)) return '';
    var retried = false;
    for (var attempt = 0; attempt < 8; attempt++) {
      final code = _next();
      if (code == oldCode) continue;
      while (_active(ownerUid)) {
        RecordModel? row;
        try {
          row = await client
              .collection('invite_codes')
              .create(
                body: {
                  'code': code,
                  'owner_uid': ownerUid,
                  if (group.isNotEmpty) 'group_id': group,
                },
              )
              .timeout(_deadline);
        } on ClientException catch (error) {
          if (_collision(error)) break;
          if (!_active(ownerUid)) return '';
          if (error.statusCode == 401 && !retried) {
            retried = true;
            try {
              await client.refreshSession(after401: true);
            } catch (_) {
              return '';
            }
            continue;
          }
          if (error.statusCode != 0 && error.statusCode < 500) return '';
          // Ответ мог пропасть уже после вставки. Один запрос по тому же
          // коду безопаснее, чем ещё семь созданий с разными адресами.
          row = await _lookup(code, ownerUid);
        } on TimeoutException {
          if (!_active(ownerUid)) return '';
          row = await _lookup(code, ownerUid);
        } catch (_) {
          return '';
        }
        if (!_active(ownerUid) ||
            row == null ||
            row.id.isEmpty ||
            row.getStringValue('code') != code ||
            row.getStringValue('owner_uid') != ownerUid ||
            row.getStringValue('group_id') != group) {
          return '';
        }
        ConfirmedInviteCodes.confirm(code, ownerUid: ownerUid, groupId: group);
        if (oldCode != null && oldCode.isNotEmpty) await delete(oldCode);
        return _active(ownerUid) ? code : '';
      }
      if (!_active(ownerUid)) return '';
    }
    return '';
  }
}

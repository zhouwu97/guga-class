import '../../../ai_endpoint.dart';
import 'capabilities.dart';

/// 标准化 API Origin（仅保留 scheme://host[:non-default-port]），用于按服务商隔离授权。
String? normalizeApiOrigin(String? rawUrl) {
  if (rawUrl == null || rawUrl.trim().isEmpty) return null;
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || uri.host.isEmpty) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') return null;
  final host = uri.host.toLowerCase();
  final hasExplicitNonDefaultPort =
      uri.hasPort &&
      !((scheme == 'https' && uri.port == 443) ||
          (scheme == 'http' && uri.port == 80));
  return hasExplicitNonDefaultPort
      ? '$scheme://$host:${uri.port}'
      : '$scheme://$host';
}

enum ProviderConsentDecision { unset, allowOnce, allowAlways, deny }

enum ProviderConsentChannel { chatMemory, embedding }

/// 服务商隐私授权存储：按标准化 API Origin 分别记录对话记忆授权和向量接口授权。
/// 与历史对话切换服务商的授权相互独立，不进入课表备份或记忆迁移包。
class ProviderConsentStore {
  ProviderConsentStore({
    Map<String, ProviderConsentDecision>? persistentChat,
    Map<String, ProviderConsentDecision>? persistentEmbedding,
  }) : _persistentChat = Map<String, ProviderConsentDecision>.from(
         persistentChat ?? const {},
       ),
       _persistentEmbedding = Map<String, ProviderConsentDecision>.from(
         persistentEmbedding ?? const {},
       );

  factory ProviderConsentStore.fromJson(Object? raw) {
    if (raw is! Map) return ProviderConsentStore();
    Map<String, ProviderConsentDecision> readMap(Object? source) {
      final out = <String, ProviderConsentDecision>{};
      if (source is! Map) return out;
      for (final entry in source.entries) {
        final origin = normalizeApiOrigin('${entry.key}');
        if (origin == null) continue;
        final decision = switch (entry.value) {
          'allowAlways' => ProviderConsentDecision.allowAlways,
          'deny' => ProviderConsentDecision.deny,
          _ => ProviderConsentDecision.unset,
        };
        if (decision != ProviderConsentDecision.unset) {
          out[origin] = decision;
        }
      }
      return out;
    }

    return ProviderConsentStore(
      persistentChat: readMap(raw['chatMemory']),
      persistentEmbedding: readMap(raw['embedding']),
    );
  }

  final Map<String, ProviderConsentDecision> _persistentChat;
  final Map<String, ProviderConsentDecision> _persistentEmbedding;
  final Map<String, ProviderConsentDecision> _sessionOnceChat = {};
  final Map<String, ProviderConsentDecision> _sessionOnceEmbedding = {};

  Map<String, ProviderConsentDecision> _persistent(
    ProviderConsentChannel channel,
  ) => channel == ProviderConsentChannel.chatMemory
      ? _persistentChat
      : _persistentEmbedding;

  Map<String, ProviderConsentDecision> _once(ProviderConsentChannel channel) =>
      channel == ProviderConsentChannel.chatMemory
      ? _sessionOnceChat
      : _sessionOnceEmbedding;

  ProviderConsentDecision decisionFor(
    String? urlOrOrigin, {
    ProviderConsentChannel channel = ProviderConsentChannel.chatMemory,
  }) {
    final origin = normalizeApiOrigin(urlOrOrigin);
    if (origin == null) return ProviderConsentDecision.unset;
    final once = _once(channel)[origin];
    if (once != null) return once;
    return _persistent(channel)[origin] ?? ProviderConsentDecision.unset;
  }

  bool isAllowed(
    String? urlOrOrigin, {
    ProviderConsentChannel channel = ProviderConsentChannel.chatMemory,
  }) {
    final d = decisionFor(urlOrOrigin, channel: channel);
    return d == ProviderConsentDecision.allowAlways ||
        d == ProviderConsentDecision.allowOnce;
  }

  bool needsPrompt(
    String? urlOrOrigin, {
    ProviderConsentChannel channel = ProviderConsentChannel.chatMemory,
  }) {
    final origin = normalizeApiOrigin(urlOrOrigin);
    if (origin == null) return false;
    return decisionFor(origin, channel: channel) ==
        ProviderConsentDecision.unset;
  }

  void record(
    String urlOrOrigin,
    ProviderConsentDecision decision, {
    ProviderConsentChannel channel = ProviderConsentChannel.chatMemory,
  }) {
    final origin = normalizeApiOrigin(urlOrOrigin);
    if (origin == null) return;
    switch (decision) {
      case ProviderConsentDecision.allowAlways:
        _once(channel).remove(origin);
        _persistent(channel)[origin] = ProviderConsentDecision.allowAlways;
      case ProviderConsentDecision.deny:
        _once(channel).remove(origin);
        _persistent(channel)[origin] = ProviderConsentDecision.deny;
      case ProviderConsentDecision.allowOnce:
        _once(channel)[origin] = ProviderConsentDecision.allowOnce;
      case ProviderConsentDecision.unset:
        _once(channel).remove(origin);
        _persistent(channel).remove(origin);
    }
  }

  /// 消费「本次允许」的一次性授权（切换会话、清空上下文、完成一轮后可调用）。
  void clearOnce({ProviderConsentChannel? channel}) {
    if (channel == null || channel == ProviderConsentChannel.chatMemory) {
      _sessionOnceChat.clear();
    }
    if (channel == null || channel == ProviderConsentChannel.embedding) {
      _sessionOnceEmbedding.clear();
    }
  }

  void revokeOrigin(String urlOrOrigin) {
    final origin = normalizeApiOrigin(urlOrOrigin);
    if (origin == null) return;
    _persistentChat.remove(origin);
    _persistentEmbedding.remove(origin);
    _sessionOnceChat.remove(origin);
    _sessionOnceEmbedding.remove(origin);
  }

  void revokeAll() {
    _persistentChat.clear();
    _persistentEmbedding.clear();
    _sessionOnceChat.clear();
    _sessionOnceEmbedding.clear();
  }

  Map<String, dynamic> toJson() => {
    'chatMemory': {
      for (final e in _persistentChat.entries) e.key: e.value.name,
    },
    'embedding': {
      for (final e in _persistentEmbedding.entries) e.key: e.value.name,
    },
  };
}

enum MemoryOperation {
  autoRecall,
  activeSearch,
  explicitWrite,
  autoWrite,
  periodicReview,
  toolUpdate,
  toolForget,
  bulkModify,
  overwriteLocked,
  deleteAll,
  exportArchive,
  importArchive,
}

enum MemoryPolicyOutcome {
  allowed,
  needsConfirmation,
  needsProviderConsent,
  denied,
}

class MemoryPolicyDecision {
  const MemoryPolicyDecision(this.outcome, {this.reason = ''});

  final MemoryPolicyOutcome outcome;
  final String reason;

  bool get isAllowed => outcome == MemoryPolicyOutcome.allowed;
  bool get requiresConfirmation =>
      outcome == MemoryPolicyOutcome.needsConfirmation;
  bool get requiresProviderConsent =>
      outcome == MemoryPolicyOutcome.needsProviderConsent;
  bool get isDenied => outcome == MemoryPolicyOutcome.denied;
}

/// 统一记忆权限策略。所有自动召回、主动搜索、写入、周期整理、工具与迁移操作
/// 都必须通过本策略检查，禁止把记忆权限判断分散在 UI 或工具中。
class MemoryPolicy {
  const MemoryPolicy({
    this.builtinEnabled = aiBuiltinEnabled,
    this.incognito = false,
    this.temporaryPersonalization = false,
    this.memoryEnabled = true,
    this.autoMemory = false,
    this.referenceChats = false,
    this.credentials = const {},
    this.periodicReviewTurns = 0,
    this.providerUrl,
    this.embeddingUrl,
    this.consents,
    this.capabilities = AiCapabilityPolicy.allowAll,
    this.activeWorkspaceId,
    this.activeSessionId,
    this.storeReadOnlyProtected = false,
  });

  final bool builtinEnabled;
  final bool incognito;
  final bool temporaryPersonalization;
  bool get personalReads => !incognito || temporaryPersonalization;
  final bool memoryEnabled;
  final bool autoMemory;
  final bool referenceChats;
  final Set<String> credentials;
  bool hasCredential(String text) =>
      credentials.any((value) => value.isNotEmpty && text.contains(value));
  final int periodicReviewTurns;
  final String? providerUrl;
  final String? embeddingUrl;
  final ProviderConsentStore? consents;
  final AiCapabilityPolicy capabilities;
  final String? activeWorkspaceId;
  final String? activeSessionId;
  final bool storeReadOnlyProtected;

  String? get providerOrigin => normalizeApiOrigin(providerUrl);
  String? get embeddingOrigin => normalizeApiOrigin(embeddingUrl);

  // 本会话只回查已发给同一服务商的消息。跨会话仍需额外的开关和发送授权。
  bool get canSearchSession =>
      builtinEnabled &&
      providerOrigin != null &&
      (!incognito || evaluate(MemoryOperation.activeSearch).isAllowed);
  bool get canSearchLibrary => !incognito && canSearchSession;

  bool get canReferenceChats =>
      referenceChats &&
      canSearchSession &&
      capabilities.allows(AiCapability.readMemory) &&
      _checkProviderConsent(ProviderConsentChannel.chatMemory).isAllowed;

  bool canAccessScope({
    required String scope,
    String? itemWorkspaceId,
    String? itemSessionId,
  }) {
    switch (scope) {
      case 'global':
        return true;
      case 'workspace':
        return activeWorkspaceId != null &&
            activeWorkspaceId!.isNotEmpty &&
            itemWorkspaceId == activeWorkspaceId;
      case 'session':
        return activeSessionId != null &&
            activeSessionId!.isNotEmpty &&
            itemSessionId == activeSessionId;
      default:
        return false;
    }
  }

  MemoryPolicyDecision evaluate(
    MemoryOperation op, {
    bool isExplicitUserRequest = false,
    bool touchesLocked = false,
    int affectedCount = 1,
  }) {
    if (!builtinEnabled) {
      return const MemoryPolicyDecision(
        MemoryPolicyOutcome.denied,
        reason: '当前发行版不支持内置长期记忆',
      );
    }

    // 导出/导入不受临时对话状态影响（属于用户主动的本地数据管理操作）
    if (op == MemoryOperation.exportArchive) {
      return const MemoryPolicyDecision(MemoryPolicyOutcome.allowed);
    }
    if (op == MemoryOperation.importArchive) {
      if (storeReadOnlyProtected) {
        return const MemoryPolicyDecision(
          MemoryPolicyOutcome.denied,
          reason: '记忆库当前处于只读保护态，请先恢复或重置',
        );
      }
      return const MemoryPolicyDecision(
        MemoryPolicyOutcome.needsConfirmation,
        reason: '导入记忆需要预览变更并确认',
      );
    }

    final read =
        op == MemoryOperation.autoRecall || op == MemoryOperation.activeSearch;
    if (incognito && (!read || !personalReads)) {
      return MemoryPolicyDecision(
        MemoryPolicyOutcome.denied,
        reason: read ? '临时对话已关闭个性化' : '临时对话不写入长期记忆',
      );
    }
    if (!memoryEnabled) {
      return const MemoryPolicyDecision(
        MemoryPolicyOutcome.denied,
        reason: '长期记忆总开关已关闭',
      );
    }

    switch (op) {
      case MemoryOperation.autoRecall:
      case MemoryOperation.activeSearch:
        if (!capabilities.allows(AiCapability.readMemory)) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '当前能力策略禁止读取长期记忆',
          );
        }
        return _checkProviderConsent(ProviderConsentChannel.chatMemory);

      case MemoryOperation.explicitWrite:
        if (storeReadOnlyProtected) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '记忆库当前处于只读保护态，已阻止覆盖写入',
          );
        }
        if (!capabilities.allows(AiCapability.writeMemory)) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '当前能力策略禁止写入长期记忆',
          );
        }
        if (touchesLocked) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.needsConfirmation,
            reason: '修改已锁定记忆需要用户确认',
          );
        }
        return const MemoryPolicyDecision(MemoryPolicyOutcome.allowed);

      case MemoryOperation.autoWrite:
        if (storeReadOnlyProtected) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '记忆库当前处于只读保护态',
          );
        }
        if (!autoMemory) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '自动记忆已关闭',
          );
        }
        if (!capabilities.allows(AiCapability.writeMemory)) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '当前能力策略禁止写入长期记忆',
          );
        }
        if (touchesLocked) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '已锁定的记忆不可自动覆盖',
          );
        }
        return _checkProviderConsent(ProviderConsentChannel.chatMemory);

      case MemoryOperation.periodicReview:
        if (!autoMemory) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '自动记忆已关闭',
          );
        }
        if (storeReadOnlyProtected) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '记忆库当前处于只读保护态',
          );
        }
        if (consents?.decisionFor(providerUrl) ==
            ProviderConsentDecision.allowOnce) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '本次授权不含周期整理',
          );
        }
        if (!capabilities.allows(AiCapability.readMemory) ||
            !capabilities.allows(AiCapability.writeMemory)) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '当前能力策略禁止记忆读写',
          );
        }
        return _checkProviderConsent(ProviderConsentChannel.chatMemory);

      case MemoryOperation.toolUpdate:
      case MemoryOperation.toolForget:
        if (storeReadOnlyProtected) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '记忆库当前处于只读保护态',
          );
        }
        if (!capabilities.allows(AiCapability.writeMemory)) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '当前能力策略禁止记忆写入',
          );
        }
        if (touchesLocked || affectedCount > 3) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.needsConfirmation,
            reason: '批量修改或覆盖锁定记忆需要用户明确确认',
          );
        }
        if (!autoMemory && !isExplicitUserRequest) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.needsConfirmation,
            reason: '自动记忆关闭时，模型工具不能自动写入，需由用户确认',
          );
        }
        return const MemoryPolicyDecision(MemoryPolicyOutcome.allowed);

      case MemoryOperation.bulkModify:
      case MemoryOperation.overwriteLocked:
      case MemoryOperation.deleteAll:
        if (storeReadOnlyProtected && op != MemoryOperation.deleteAll) {
          return const MemoryPolicyDecision(
            MemoryPolicyOutcome.denied,
            reason: '记忆库当前处于只读保护态',
          );
        }
        return const MemoryPolicyDecision(
          MemoryPolicyOutcome.needsConfirmation,
          reason: '高影响记忆操作必须经过用户明确确认',
        );

      case MemoryOperation.exportArchive:
      case MemoryOperation.importArchive:
        return const MemoryPolicyDecision(MemoryPolicyOutcome.allowed);
    }
  }

  /// 检查独立 Embedding 接口是否经过单独授权（禁止自动复用 Chat Completion 地址）。
  MemoryPolicyDecision evaluateEmbedding() {
    if (!builtinEnabled || incognito || !memoryEnabled) {
      return const MemoryPolicyDecision(
        MemoryPolicyOutcome.denied,
        reason: '当前状态不允许调用向量检索接口',
      );
    }
    if (embeddingOrigin == null) {
      return const MemoryPolicyDecision(
        MemoryPolicyOutcome.denied,
        reason: '未配置独立的 Embedding 接口',
      );
    }
    return _checkProviderConsent(
      ProviderConsentChannel.embedding,
      urlOverride: embeddingUrl,
    );
  }

  MemoryPolicyDecision _checkProviderConsent(
    ProviderConsentChannel channel, {
    String? urlOverride,
  }) {
    final target = urlOverride ?? providerUrl;
    final origin = normalizeApiOrigin(target);
    if (origin == null) {
      return const MemoryPolicyDecision(
        MemoryPolicyOutcome.denied,
        reason: '未配置合法的 AI 服务商地址',
      );
    }
    final store = consents;
    if (store == null) {
      return const MemoryPolicyDecision(
        MemoryPolicyOutcome.needsProviderConsent,
        reason: '首次向此服务商发送记忆需要授权',
      );
    }
    return switch (store.decisionFor(origin, channel: channel)) {
      ProviderConsentDecision.allowAlways ||
      ProviderConsentDecision.allowOnce => const MemoryPolicyDecision(
        MemoryPolicyOutcome.allowed,
      ),
      ProviderConsentDecision.deny => const MemoryPolicyDecision(
        MemoryPolicyOutcome.denied,
        reason: '已拒绝向该服务商发送长期记忆',
      ),
      ProviderConsentDecision.unset => const MemoryPolicyDecision(
        MemoryPolicyOutcome.needsProviderConsent,
        reason: '首次向此服务商发送记忆需要授权',
      ),
    };
  }
}

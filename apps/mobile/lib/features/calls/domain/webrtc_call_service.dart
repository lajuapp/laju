import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import '../../../core/core.dart';

/// WebRTCCallService — Handles real-time peer-to-peer WebRTC audio/video call
/// with dual signaling (WebSocket + REST API fallback) and resilient media handling.
class WebRTCCallService {
  WebRTCCallService._();
  static final WebRTCCallService instance = WebRTCCallService._();

  // WebSocket for signaling
  WebSocket? _ws;
  bool _wsConnected = false;
  Timer? _wsReconnectTimer;
  Timer? _wsPingTimer;
  String? _currentCallId;
  String? _remoteUserId;
  bool _isInitiator = false;
  bool _isGroupMode = false;
  bool useLessDataForCalls = false;

  // Multi-peer Full-Mesh WebRTC state (used when _isGroupMode == true)
  final Map<String, RTCPeerConnection> _groupPeerConnections = {};
  final Map<String, MediaStream> _groupRemoteStreams = {};
  final Map<String, RTCVideoRenderer> _groupRemoteRenderers = {};
  final Map<String, List<RTCIceCandidate>> _groupPendingCandidates = {};
  final Map<String, bool> _groupHasRemoteDesc = {};
  final Map<String, bool> _groupRemoteVideoEnabled = {};
  final Map<String, RTCPeerConnectionState> _groupPeerStates = {};

  // WebRTC
  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  MediaStream? _remoteStream;
  RTCVideoRenderer? _localRenderer;
  RTCVideoRenderer? _remoteRenderer;
  bool _isInitializing = false;
  bool _isNegotiating = false;
  bool _renegotiationPending = false;
  bool _hasVideoNegotiated = false;
  bool _remoteVideoEnabled = false;
  int _eventSeq = 0;
  String? _lastProcessedOfferSdp;
  String? _lastProcessedAnswerSdp;
  RTCSessionDescription? _localDescription;
  RTCSessionDescription? _pendingRemoteOffer;

  // ICE Candidate Queue (avoids dropping candidates arriving before remote description)
  final List<RTCIceCandidate> _pendingIceCandidates = [];
  bool _hasRemoteDescription = false;
  final Set<String> _processedSignalKeys = {};

  // Callbacks
  Function(RTCVideoRenderer local, RTCVideoRenderer remote)? onRendererReady;
  Function()? onCallConnected;
  Function()? onCallEnded;
  Function(String errorMsg)? onError;
  Function(Map<String, dynamic> event)? onSignalingEvent;
  Function(bool enabled, bool upgradeRequest)? onRemoteVideoStateChanged;
  Function(String peerId, RTCVideoRenderer renderer, bool hasVideo)? onGroupPeerStreamReady;
  Function(String peerId, RTCPeerConnectionState state)? onGroupPeerStateChanged;

  RTCVideoRenderer? remoteRendererForPeer(String peerId) => _groupRemoteRenderers[peerId];
  bool isPeerVideoReady(String peerId) {
    final renderer = _groupRemoteRenderers[peerId];
    final stream = _groupRemoteStreams[peerId];
    return renderer != null &&
        renderer.srcObject != null &&
        stream != null &&
        stream.getVideoTracks().isNotEmpty &&
        (_groupRemoteVideoEnabled[peerId] ?? false);
  }
  bool isPeerConnected(String peerId) =>
      _groupPeerStates[peerId] == RTCPeerConnectionState.RTCPeerConnectionStateConnected;

  bool get isConnected => _wsConnected;
  bool get hasPeerConnection => _peerConnection != null;
  bool get isRemoteVideoEnabled => _remoteVideoEnabled;
  MediaStream? get localStream => _localStream;
  MediaStream? get remoteStream => _remoteStream;

  bool get isLocalVideoReady =>
      _localRenderer != null &&
      _localRenderer!.srcObject != null &&
      _localStream != null &&
      _localStream!.getVideoTracks().any((t) => t.enabled);

  bool get isRemoteVideoReady =>
      _remoteRenderer != null &&
      _remoteRenderer!.srcObject != null &&
      _remoteStream != null &&
      _remoteStream!.getVideoTracks().isNotEmpty &&
      _remoteVideoEnabled;

  final ValueNotifier<RTCPeerConnectionState> connectionStateNotifier =
      ValueNotifier<RTCPeerConnectionState>(RTCPeerConnectionState.RTCPeerConnectionStateNew);

  static const Map<String, dynamic> _defaultIceConfig = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
      {'urls': 'stun:stun2.l.google.com:19302'},
    ],
    'sdpSemantics': 'unified-plan',
    'iceCandidatePoolSize': 10,
  };

  /// Fetches fresh STUN + self-hosted coturn ephemeral HMAC-SHA1 TURN credentials
  /// from GET /calls/ice-servers so calls never leak metadata through public third-party TURN relays.
  Future<Map<String, dynamic>> _resolveIceConfiguration() async {
    try {
      final res = await ApiClient.instance
          .get(ApiEndpoints.callIceServers, timeout: const Duration(seconds: 4));
      if (res.isSuccess && res.rawJson is Map && res.rawJson['iceServers'] is List) {
        final servers = res.rawJson['iceServers'] as List;
        if (servers.isNotEmpty) {
          return {
            'iceServers': servers,
            'sdpSemantics': 'unified-plan',
            'iceCandidatePoolSize': 10,
          };
        }
      }
    } catch (e) {
      debugPrint('[WebRTC] Dynamic ICE server fetch failed (falling back to STUN): $e');
    }
    return _defaultIceConfig;
  }

  static const Map<String, dynamic> _offerConstraints = {
    'mandatory': {
      'OfferToReceiveAudio': 'true',
      'OfferToReceiveVideo': 'true',
    },
    'optional': [],
  };

  bool _offerSent = false;

  // ── WebSocket Connection ──────────────────────────────────────────────────

  Future<void> connectSignaling({
    required String callId,
    required bool isInitiator,
    String? remoteUserId,
    bool isGroup = false,
  }) async {
    _currentCallId = callId;
    _isInitiator = isInitiator;
    _remoteUserId = remoteUserId;
    _isGroupMode = isGroup;
    await _connectWebSocket();
    if (!_isGroupMode && _isInitiator && _peerConnection != null) {
      ensureOfferCreatedAndSent();
    }
  }

  Future<void> _connectWebSocket() async {
    try {
      final token = ApiClient.instance.authToken ?? '';
      if (token.isEmpty) {
        debugPrint('[WebRTC] No auth token, skipping WebSocket signaling');
        return;
      }

      final wsBase = EnvConfig.instance.websocketUrl;
      final wsUrl = '$wsBase/ws/calls';
      debugPrint('[WebRTC] Connecting to signaling: $wsUrl (Bearer header auth)');

      _ws = await WebSocket.connect(
        wsUrl,
        headers: {'Authorization': 'Bearer $token'},
        customClient: ApiClient.instance.createHttpClient(timeout: const Duration(seconds: 8)),
      ).timeout(const Duration(seconds: 8));
      _wsConnected = true;
      debugPrint('[WebRTC] Signaling WebSocket connected');

      _ws!.listen(
        _onSignalingMessage,
        onDone: _onWsDone,
        onError: _onWsError,
        cancelOnError: false,
      );

      // Join the call room
      _wsSend({'event': 'join_call', 'data': {'callId': _currentCallId}});

      // Start ping to keep connection alive
      _startWsPing();
    } catch (e) {
      debugPrint('[WebRTC] WS connect error (will use REST fallback): $e');
      _wsConnected = false;
      _scheduleReconnect();
    }
  }

  void _onSignalingMessage(dynamic raw) {
    try {
      final data = json.decode(raw as String) as Map<String, dynamic>;
      var type = (data['type'] as String? ?? data['event'] as String? ?? '').toUpperCase();
      var signalPayload = data;

      // Unpack nested signal envelope if present
      if (type == 'CALL_SIGNAL' && data['signal'] is Map) {
        signalPayload = Map<String, dynamic>.from(data['signal'] as Map);
        type = ((signalPayload['type'] as String?) ?? (signalPayload['event'] as String?) ?? '').toUpperCase();
      }

      debugPrint('[WebRTC] Signaling received via WS: $type');

      onSignalingEvent?.call(data);

      switch (type) {
        case 'CONNECTED':
          if (!_isGroupMode && _isInitiator) {
            ensureOfferCreatedAndSent(forceResend: true);
          }
          break;

        case 'PEER_JOINED':
        case 'CALL_ACCEPTED':
          final peerId = (data['userId'] ?? data['participantId'])?.toString();
          final myId = ApiClient.instance.userId;
          if (_isGroupMode && peerId != null && peerId.isNotEmpty && peerId != myId) {
            unawaited(_createAndSendGroupOffer(peerId));
          } else if (!_isGroupMode && _isInitiator) {
            ensureOfferCreatedAndSent(forceResend: true);
          }
          break;

        case 'PEER_LEFT':
        case 'CALL_PARTICIPANT_REJECTED':
          final leftPeerId = (data['userId'] ?? data['participantId'])?.toString();
          if (_isGroupMode && leftPeerId != null && leftPeerId.isNotEmpty) {
            unawaited(_disposeGroupPeer(leftPeerId));
          }
          break;

        case 'CALL_ENDED':
        case 'CALL_REJECTED':
          if (!_isGroupMode || type == 'CALL_ENDED') {
            onCallEnded?.call();
          }
          break;

        case 'RESTART_ICE':
          debugPrint('[WebRTC] Remote requested ICE restart');
          renegotiate(iceRestart: true);
          break;

        default:
          handleRemoteSignal(signalPayload);
          break;
      }
    } catch (e) {
      debugPrint('[WebRTC] Signaling parse error: $e');
    }
  }

  void _onWsDone() {
    debugPrint('[WebRTC] WS closed');
    _wsConnected = false;
    _scheduleReconnect();
  }

  void _onWsError(dynamic error) {
    debugPrint('[WebRTC] WS error: $error');
    _wsConnected = false;
  }

  void _scheduleReconnect() {
    _wsReconnectTimer?.cancel();
    _wsReconnectTimer = Timer(const Duration(seconds: 4), () {
      if (!_wsConnected && _currentCallId != null) {
        _connectWebSocket();
      }
    });
  }

  void _startWsPing() {
    _wsPingTimer?.cancel();
    _wsPingTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (_wsConnected && _ws != null) {
        _wsSend({'event': 'ping'});
      }
    });
  }

  void _wsSend(Map<String, dynamic> data) {
    if (_ws != null && _wsConnected) {
      try {
        _ws!.add(json.encode(data));
      } catch (e) {
        debugPrint('[WebRTC] WS send error: $e');
      }
    }
  }

  // ── Dual Signaling Dispatcher ─────────────────────────────────────────────

  void _sendSignal(String event, Map<String, dynamic> data) {
    // 1. Send via WebSocket if connected
    _wsSend({'event': event, 'data': data});

    // 2. Also send via REST API fallback for guaranteed delivery
    final cid = _currentCallId;
    if (cid != null && !cid.startsWith('call-') && !cid.startsWith('group-')) {
      unawaited(() async {
        try {
          await ApiClient.instance.post(
            ApiEndpoints.callSignal(cid),
            body: {
              'signal': {
                'type': event.toUpperCase(),
                'event': event,
                ...data,
              }
            },
          );
        } catch (_) {}
      }());
    }
  }

  /// Send a custom mid-call control event (e.g. VIDEO_STATE_CHANGED) via WS + REST fallback
  void sendCallEvent(String eventName, Map<String, dynamic> eventPayload) {
    final cid = _currentCallId;
    if (cid == null) return;
    _eventSeq++;
    final seq = _eventSeq;
    final ts = DateTime.now().millisecondsSinceEpoch;
    final enrichedPayload = <String, dynamic>{
      ...eventPayload,
      'seq': seq,
      'ts': ts,
    };

    // 1. Real-time WebSocket delivery
    _wsSend({
      'event': 'call_event',
      'data': {
        'callId': cid,
        'event': eventName,
        'targetUserId': _remoteUserId,
        'payload': enrichedPayload,
      },
    });

    // 2. REST API fallback so event survives transient WS disconnects
    if (!cid.startsWith('call-') && !cid.startsWith('group-')) {
      unawaited(() async {
        try {
          await ApiClient.instance.post(
            ApiEndpoints.callSignal(cid),
            body: {
              'signal': {
                'type': eventName.toUpperCase(),
                'event': eventName,
                'callId': cid,
                'targetUserId': _remoteUserId,
                'payload': enrichedPayload,
              },
            },
          );
        } catch (_) {}
      }());
    }
  }

  /// Process incoming signal from either WebSocket or REST polling
  void handleRemoteSignal(Map<String, dynamic> data) {
    var payload = data;
    var type = ((data['type'] as String?) ?? (data['event'] as String?) ?? '').toUpperCase();
    final outerFromUserId = data['fromUserId']?.toString();
    if (type == 'CALL_SIGNAL' && data['signal'] is Map) {
      payload = Map<String, dynamic>.from(data['signal'] as Map);
      type = ((payload['type'] as String?) ?? (payload['event'] as String?) ?? '').toUpperCase();
    }
    if (type.isEmpty) return;

    // Ignore our own echoed signals
    final myUserId = ApiClient.instance.userId;
    final fromUserId = payload['fromUserId']?.toString() ?? outerFromUserId;
    if (myUserId != null && myUserId.isNotEmpty && fromUserId == myUserId) {
      return;
    }

    // If this signal is targeted to another specific user in a group mesh, ignore it
    final targetUserId = payload['targetUserId']?.toString() ?? data['targetUserId']?.toString();
    if (_isGroupMode &&
        targetUserId != null &&
        targetUserId.isNotEmpty &&
        myUserId != null &&
        myUserId.isNotEmpty &&
        targetUserId != myUserId) {
      return;
    }

    // Group full-mesh signaling routing (keyed by fromUserId)
    if (_isGroupMode && fromUserId != null && fromUserId.isNotEmpty) {
      if (type == 'VIDEO_STATE_CHANGED') {
        final inner = payload['payload'] is Map
            ? Map<String, dynamic>.from(payload['payload'] as Map)
            : payload;
        final enabled = inner['videoEnabled'] == true;
        _groupRemoteVideoEnabled[fromUserId] = enabled;
        final r = _groupRemoteRenderers[fromUserId];
        if (r != null) {
          onGroupPeerStreamReady?.call(fromUserId, r, enabled);
        }
        return;
      }
      final meshSigKey = 'mesh-$fromUserId-$type-${json.encode(payload['sdp'] ?? payload['candidate'] ?? '')}';
      if (_processedSignalKeys.contains(meshSigKey)) return;
      _processedSignalKeys.add(meshSigKey);
      if (type == 'WEBRTC_OFFER' && payload['sdp'] != null) {
        final sdpMap = payload['sdp'] is Map ? payload['sdp'] : json.decode(payload['sdp'].toString());
        unawaited(_handleGroupRemoteOffer(fromUserId, RTCSessionDescription(sdpMap['sdp'], sdpMap['type'])));
        return;
      } else if (type == 'WEBRTC_ANSWER' && payload['sdp'] != null) {
        final sdpMap = payload['sdp'] is Map ? payload['sdp'] : json.decode(payload['sdp'].toString());
        unawaited(_handleGroupRemoteAnswer(fromUserId, RTCSessionDescription(sdpMap['sdp'], sdpMap['type'])));
        return;
      } else if (type == 'ICE_CANDIDATE' && payload['candidate'] != null) {
        final cMap = payload['candidate'] is Map ? payload['candidate'] : json.decode(payload['candidate'].toString());
        unawaited(_handleGroupRemoteIceCandidate(
          fromUserId,
          RTCIceCandidate(cMap['candidate'], cMap['sdpMid'], cMap['sdpMLineIndex']),
        ));
        return;
      }
    }

    // Handle control events (e.g., VIDEO_STATE_CHANGED) with seq/ts deduplication
    if (type == 'VIDEO_STATE_CHANGED') {
      final inner = payload['payload'] is Map
          ? Map<String, dynamic>.from(payload['payload'] as Map)
          : payload;
      final sigKey = '$type-${inner['seq'] ?? ''}-${inner['ts'] ?? ''}-${inner['videoEnabled']}';
      if (_processedSignalKeys.contains(sigKey)) return;
      _processedSignalKeys.add(sigKey);

      final enabled = inner['videoEnabled'] == true;
      final upgradeRequest = inner['upgradeRequest'] == true;
      debugPrint('[WebRTC] Remote VIDEO_STATE_CHANGED: enabled=$enabled, upgradeRequest=$upgradeRequest');
      _remoteVideoEnabled = enabled;
      if (enabled) {
        unawaited(_syncRemoteVideoReceivers());
      }
      onRemoteVideoStateChanged?.call(enabled, upgradeRequest);
      if (_localRenderer != null && _remoteRenderer != null) {
        onRendererReady?.call(_localRenderer!, _remoteRenderer!);
      }
      return;
    }

    if (type == 'RESTART_ICE') {
      renegotiate(iceRestart: true);
      return;
    }

    // If PeerConnection isn't initialized yet, buffer early WEBRTC_OFFER instead of dropping it!
    if (type == 'WEBRTC_OFFER' && _peerConnection == null) {
      final sdp = payload['sdp'];
      if (sdp != null) {
        final sdpMap = sdp is Map ? sdp : json.decode(sdp.toString());
        _pendingRemoteOffer = RTCSessionDescription(sdpMap['sdp'], sdpMap['type']);
        debugPrint('[WebRTC] Buffered early WEBRTC_OFFER until PeerConnection is ready');
      }
      return;
    }

    // Deduplicate identical SDP / ICE signals
    final sigKey = '$type-${json.encode(payload['sdp'] ?? payload['candidate'] ?? '')}';
    if (_processedSignalKeys.contains(sigKey)) return;
    _processedSignalKeys.add(sigKey);

    debugPrint('[WebRTC] handleRemoteSignal: $type');

    switch (type) {
      case 'WEBRTC_OFFER':
        final sdp = payload['sdp'];
        if (sdp != null) {
          final sdpMap = sdp is Map ? sdp : json.decode(sdp.toString());
          _handleRemoteOffer(RTCSessionDescription(sdpMap['sdp'], sdpMap['type']));
        }
        break;

      case 'WEBRTC_ANSWER':
        final sdp = payload['sdp'];
        if (sdp != null) {
          final sdpMap = sdp is Map ? sdp : json.decode(sdp.toString());
          _handleRemoteAnswer(RTCSessionDescription(sdpMap['sdp'], sdpMap['type']));
        }
        break;

      case 'ICE_CANDIDATE':
        final candidate = payload['candidate'];
        if (candidate != null) {
          final cMap = candidate is Map ? candidate : json.decode(candidate.toString());
          _handleRemoteIceCandidate(RTCIceCandidate(
            cMap['candidate'],
            cMap['sdpMid'],
            cMap['sdpMLineIndex'],
          ));
        }
        break;
    }
  }

  // ── WebRTC Peer Connection ────────────────────────────────────────────────

  Future<void> initializePeerConnection({
    required bool isVideo,
    required bool isAudio,
  }) async {
    if (_isInitializing) {
      debugPrint('[WebRTC] PeerConnection is already initializing, skipping duplicate call');
      return;
    }
    if (_peerConnection != null) {
      debugPrint('[WebRTC] PeerConnection already exists, skipping re-initialization');
      return;
    }
    _isInitializing = true;

    try {
      _hasRemoteDescription = false;
      _isNegotiating = false;
      _renegotiationPending = false;
      _hasVideoNegotiated = isVideo;
      _remoteVideoEnabled = isVideo;
      _pendingIceCandidates.clear();
      _processedSignalKeys.clear();
      _offerSent = false;
      _lastProcessedOfferSdp = null;
      _lastProcessedAnswerSdp = null;
      _localDescription = null;

      // Initialize renderers
      _localRenderer = RTCVideoRenderer();
      _remoteRenderer = RTCVideoRenderer();
      await _localRenderer!.initialize();
      await _remoteRenderer!.initialize();

      // Get local media stream with flexible constraints & automatic fallback
      if (isVideo || isAudio) {
        try {
          final Map<String, dynamic> mediaConstraints = {
            'audio': isAudio ? {
              'echoCancellation': true,
              'noiseSuppression': true,
              'autoGainControl': true,
              'highpassFilter': true,
              'typingNoiseDetection': true,
            } : false,
            'video': isVideo ? {
              'facingMode': 'user',
              'optional': [
                {'minWidth': '320'},
                {'minHeight': '240'},
                {'maxWidth': useLessDataForCalls ? '640' : '1280'},
                {'maxHeight': useLessDataForCalls ? '360' : '720'},
                {'maxFrameRate': useLessDataForCalls ? '15' : '30'},
              ],
            } : false,
          };

          _localStream = await navigator.mediaDevices.getUserMedia(mediaConstraints);
        } catch (e) {
          debugPrint('[WebRTC] Adaptive getUserMedia failed: $e, trying simple constraints...');
          try {
            _localStream = await navigator.mediaDevices.getUserMedia({
              'audio': isAudio,
              'video': isVideo ? {'facingMode': 'user'} : false,
            });
          } catch (e2) {
            debugPrint('[WebRTC] Basic getUserMedia also failed: $e2');
            _localStream = null;
          }
        }

        if (_localStream != null) {
          _localRenderer!.srcObject = _localStream;
          debugPrint('[WebRTC] Local stream acquired: ${_localStream!.id}');
          onRendererReady?.call(_localRenderer!, _remoteRenderer!);
        }
      }

      // Create RTCPeerConnection
      final iceConfig = await _resolveIceConfiguration();
      _peerConnection = await createPeerConnection(iceConfig);

      // Add local stream tracks to peer connection
      if (_localStream != null) {
        for (final track in _localStream!.getTracks()) {
          await _peerConnection!.addTrack(track, _localStream!);
        }
      }

      // Handle remote track (supports both stream-based and track-based modes, including mid-call video upgrades)
      _peerConnection!.onTrack = (RTCTrackEvent event) async {
        debugPrint('[WebRTC] Remote track received: ${event.track.kind}, id: ${event.track.id}');
        if (event.streams.isNotEmpty) {
          _remoteStream = event.streams.first;
          if (!_remoteStream!.getTracks().any((t) => t.id == event.track.id)) {
            await _remoteStream!.addTrack(event.track);
          }
        } else {
          _remoteStream ??= await createLocalMediaStream('remote_stream');
          if (!_remoteStream!.getTracks().any((t) => t.id == event.track.id)) {
            await _remoteStream!.addTrack(event.track);
          }
        }

        if (event.track.kind == 'video') {
          _remoteVideoEnabled = true;
          // Force renderer re-bind so newly added mid-call video tracks paint immediately
          _remoteRenderer?.srcObject = null;
          _remoteRenderer?.srcObject = _remoteStream;
          onRemoteVideoStateChanged?.call(true, false);
        } else if (_remoteRenderer != null && _remoteRenderer!.srcObject != _remoteStream) {
          _remoteRenderer!.srcObject = _remoteStream;
        }

        onCallConnected?.call();
        if (_localRenderer != null && _remoteRenderer != null) {
          onRendererReady?.call(_localRenderer!, _remoteRenderer!);
        }
      };

      _peerConnection!.onAddStream = (MediaStream stream) {
        debugPrint('[WebRTC] Remote stream added: ${stream.id}');
        _remoteStream = stream;
        if (stream.getVideoTracks().isNotEmpty) {
          _remoteVideoEnabled = true;
          onRemoteVideoStateChanged?.call(true, false);
        }
        _remoteRenderer?.srcObject = _remoteStream;
        onCallConnected?.call();
        if (_localRenderer != null && _remoteRenderer != null) {
          onRendererReady?.call(_localRenderer!, _remoteRenderer!);
        }
      };

      // ICE candidate handling
      _peerConnection!.onIceCandidate = (RTCIceCandidate candidate) {
        if (candidate.candidate != null) {
          debugPrint('[WebRTC] Local ICE candidate generated');
          _sendSignal('ice_candidate', {
            'callId': _currentCallId,
            'targetUserId': _remoteUserId,
            'candidate': {
              'candidate': candidate.candidate,
              'sdpMid': candidate.sdpMid,
              'sdpMLineIndex': candidate.sdpMLineIndex,
            },
          });
        }
      };

      // Connection state changes
      _peerConnection!.onConnectionState = (RTCPeerConnectionState state) {
        debugPrint('[WebRTC] Connection state: $state');
        connectionStateNotifier.value = state;
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          onCallConnected?.call();
          onRendererReady?.call(_localRenderer!, _remoteRenderer!);
        } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
            state == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
          _restartIce();
        }
      };

      _peerConnection!.onIceConnectionState = (RTCIceConnectionState state) {
        debugPrint('[WebRTC] ICE connection state: $state');
      };

      // Notify initial renderer readiness
      onRendererReady?.call(_localRenderer!, _remoteRenderer!);

      // Process any early remote offer that arrived while PeerConnection was initializing
      if (_pendingRemoteOffer != null) {
        final bufferedOffer = _pendingRemoteOffer!;
        _pendingRemoteOffer = null;
        debugPrint('[WebRTC] Processing buffered early WEBRTC_OFFER');
        await _handleRemoteOffer(bufferedOffer);
      } else if (_isInitiator) {
        // If initiator and peerConnection is ready, trigger offer
        Future.delayed(const Duration(milliseconds: 300), () {
          ensureOfferCreatedAndSent();
        });
      }

      debugPrint('[WebRTC] PeerConnection initialized');
    } finally {
      _isInitializing = false;
    }
  }

  /// Optimize SDP to enable Opus in-band Forward Error Correction (FEC) & DTX
  /// without ever duplicating parameters.
  String _optimizeSdp(String sdp) {
    if (sdp.isEmpty) return sdp;
    return sdp.replaceAllMapped(
      RegExp(r'(a=fmtp:\d+\s+[^\r\n]*useinbandfec=1)([^\r\n]*)'),
      (match) {
        final full = match.group(0)!;
        var updated = full;
        if (!updated.contains('usedtx=1')) {
          updated = '$updated;usedtx=1';
        }
        if (!updated.contains('maxaveragebitrate=')) {
          final maxBitrate = useLessDataForCalls ? '16000' : '32000';
          updated = '$updated;maxaveragebitrate=$maxBitrate';
        }
        return updated;
      },
    );
  }

  Future<void> ensureOfferCreatedAndSent({bool forceResend = false, bool iceRestart = false}) async {
    if (_peerConnection == null) {
      debugPrint('[WebRTC] ensureOffer: peerConnection is null, delaying...');
      return;
    }
    if (iceRestart) {
      await renegotiate(iceRestart: true);
      return;
    }
    if (_hasRemoteDescription) {
      debugPrint('[WebRTC] ensureOffer: already connected with remote description, skipping');
      return;
    }
    if (_offerSent && !forceResend) {
      debugPrint('[WebRTC] ensureOffer: Offer already sent, skipping duplicate');
      return;
    }
    _offerSent = true;
    await _createAndSendOffer(iceRestart: false, forceNewOffer: false);
  }

  /// Creates and dispatches a fresh SDP Offer for mid-call renegotiation
  /// (e.g., upgrading an audio call to video call from either side, or ICE restart).
  Future<void> renegotiate({bool iceRestart = false}) async {
    if (_peerConnection == null) return;
    if (_isNegotiating) {
      _renegotiationPending = true;
      debugPrint('[WebRTC] Renegotiation already in flight, queued follow-up');
      return;
    }
    _isNegotiating = true;
    try {
      await _createAndSendOffer(iceRestart: iceRestart, forceNewOffer: true);
    } finally {
      _isNegotiating = false;
      if (_renegotiationPending) {
        _renegotiationPending = false;
        unawaited(renegotiate(iceRestart: false));
      }
    }
  }

  Future<void> _createAndSendOffer({bool iceRestart = false, bool forceNewOffer = false}) async {
    if (_peerConnection == null) return;
    try {
      RTCSessionDescription offer;
      if (!iceRestart && !forceNewOffer && _localDescription != null && _localDescription!.type == 'offer') {
        offer = _localDescription!;
        debugPrint('[WebRTC] Reusing existing local SDP offer for resend');
      } else {
        final constraints = Map<String, dynamic>.from(_offerConstraints);
        if (iceRestart) {
          constraints['iceRestart'] = true;
        }
        final rawOffer = await _peerConnection!.createOffer(constraints);
        final optimizedSdp = _optimizeSdp(rawOffer.sdp ?? '');
        offer = RTCSessionDescription(optimizedSdp, rawOffer.type);
        await _peerConnection!.setLocalDescription(offer);
        _localDescription = offer;
      }
      debugPrint('[WebRTC] Sending SDP offer for call $_currentCallId (forceNew=$forceNewOffer, iceRestart=$iceRestart)');
      _sendSignal('webrtc_offer', {
        'callId': _currentCallId,
        'targetUserId': _remoteUserId,
        'sdp': {'type': offer.type, 'sdp': offer.sdp},
      });
    } catch (e) {
      debugPrint('[WebRTC] createOffer error: $e');
      if (!forceNewOffer) {
        _offerSent = false;
      }
    }
  }

  Future<void> _handleRemoteOffer(RTCSessionDescription offer) async {
    if (_peerConnection == null) {
      _pendingRemoteOffer = offer;
      return;
    }
    if (_lastProcessedOfferSdp == offer.sdp) {
      debugPrint('[WebRTC] Offer SDP already processed, skipping duplicate');
      return;
    }
    _lastProcessedOfferSdp = offer.sdp;
    try {
      // Polite-peer glare resolution (callee = polite, caller = impolite)
      final currentSignalingState = _peerConnection!.signalingState;
      final offerCollision =
          _isNegotiating || currentSignalingState == RTCSignalingState.RTCSignalingStateHaveLocalOffer;
      if (offerCollision) {
        final isPolite = !_isInitiator;
        if (!isPolite) {
          debugPrint('[WebRTC] Glare detected as impolite peer (caller) — ignoring colliding remote offer');
          return;
        }
        debugPrint('[WebRTC] Glare detected as polite peer (callee) — rolling back local offer');
        try {
          await _peerConnection!.setLocalDescription(RTCSessionDescription('', 'rollback'));
        } catch (rollbackErr) {
          debugPrint('[WebRTC] Rollback notice: $rollbackErr');
        }
      }

      await _peerConnection!.setRemoteDescription(offer);
      _hasRemoteDescription = true;
      await _drainPendingCandidates();

      // Ensure video transceiver accepts incoming video if remote offer offers video
      final remoteOffersVideo = (offer.sdp ?? '').contains('m=video');
      if (remoteOffersVideo) {
        try {
          final hasLocalVideo = (_localStream?.getVideoTracks().isNotEmpty ?? false);
          final transceivers = await _peerConnection!.getTransceivers();
          for (final t in transceivers) {
            final isVideo =
                t.receiver.track?.kind == 'video' || t.sender.track?.kind == 'video';
            if (isVideo) {
              await t.setDirection(
                hasLocalVideo ? TransceiverDirection.SendRecv : TransceiverDirection.RecvOnly,
              );
              break;
            }
          }
        } catch (dirErr) {
          debugPrint('[WebRTC] Transceiver direction adjustment notice: $dirErr');
        }
      }

      final rawAnswer = await _peerConnection!.createAnswer();
      final optimizedSdp = _optimizeSdp(rawAnswer.sdp ?? '');
      final answer = RTCSessionDescription(optimizedSdp, rawAnswer.type);
      await _peerConnection!.setLocalDescription(answer);
      _localDescription = answer;
      debugPrint('[WebRTC] Sending SDP answer');
      _sendSignal('webrtc_answer', {
        'callId': _currentCallId,
        'targetUserId': _remoteUserId,
        'sdp': {'type': answer.type, 'sdp': answer.sdp},
      });

      if (remoteOffersVideo) {
        await _syncRemoteVideoReceivers();
      }
    } catch (e) {
      debugPrint('[WebRTC] handleOffer error: $e');
    }
  }

  /// Ensures remote video receiver tracks are bound to _remoteStream and _remoteRenderer
  /// even when Unified Plan reuses an existing video transceiver without re-firing onTrack.
  Future<void> _syncRemoteVideoReceivers() async {
    if (_peerConnection == null) return;
    try {
      final receivers = await _peerConnection!.getReceivers();
      bool updated = false;
      for (final r in receivers) {
        final track = r.track;
        if (track != null && track.kind == 'video') {
          _remoteStream ??= await createLocalMediaStream('remote_stream');
          if (!_remoteStream!.getTracks().any((t) => t.id == track.id)) {
            await _remoteStream!.addTrack(track);
            updated = true;
          }
        }
      }
      if (_remoteStream != null && _remoteStream!.getVideoTracks().isNotEmpty && (_remoteVideoEnabled || updated)) {
        if (_remoteRenderer != null) {
          _remoteRenderer!.srcObject = null;
          _remoteRenderer!.srcObject = _remoteStream;
        }
        if (_localRenderer != null && _remoteRenderer != null) {
          onRendererReady?.call(_localRenderer!, _remoteRenderer!);
        }
      }
    } catch (e) {
      debugPrint('[WebRTC] _syncRemoteVideoReceivers notice: $e');
    }
  }

  Future<void> _handleRemoteAnswer(RTCSessionDescription answer) async {
    if (_peerConnection == null) return;
    if (_lastProcessedAnswerSdp == answer.sdp) {
      debugPrint('[WebRTC] Answer SDP already processed, skipping duplicate');
      return;
    }
    if (_peerConnection!.signalingState != RTCSignalingState.RTCSignalingStateHaveLocalOffer) {
      debugPrint('[WebRTC] Ignoring WEBRTC_ANSWER in state ${_peerConnection!.signalingState}');
      return;
    }
    _lastProcessedAnswerSdp = answer.sdp;
    try {
      await _peerConnection!.setRemoteDescription(answer);
      _hasRemoteDescription = true;
      await _drainPendingCandidates();
      await _syncRemoteVideoReceivers();
      debugPrint('[WebRTC] Remote answer set successfully');
    } catch (e) {
      debugPrint('[WebRTC] setRemoteDescription error: $e');
    }
  }

  Future<void> _handleRemoteIceCandidate(RTCIceCandidate candidate) async {
    if (_peerConnection == null) return;
    if (!_hasRemoteDescription) {
      debugPrint('[WebRTC] Queuing ICE candidate until remote description is set');
      _pendingIceCandidates.add(candidate);
      return;
    }
    try {
      await _peerConnection!.addCandidate(candidate);
      debugPrint('[WebRTC] Added remote ICE candidate');
    } catch (e) {
      debugPrint('[WebRTC] addCandidate error: $e');
    }
  }

  Future<void> _drainPendingCandidates() async {
    if (_peerConnection == null) return;
    for (final candidate in _pendingIceCandidates) {
      try {
        await _peerConnection!.addCandidate(candidate);
        debugPrint('[WebRTC] Added queued ICE candidate');
      } catch (e) {
        debugPrint('[WebRTC] add queued Candidate error: $e');
      }
    }
    _pendingIceCandidates.clear();
  }

  Future<void> _restartIce() async {
    debugPrint('[WebRTC] Restarting ICE...');
    if (_peerConnection == null) return;
    if (_isInitiator) {
      ensureOfferCreatedAndSent(forceResend: true, iceRestart: true);
    } else {
      _sendSignal('restart_ice', {
        'callId': _currentCallId,
        'targetUserId': _remoteUserId,
      });
    }
  }

  // ── Media Controls ────────────────────────────────────────────────────────

  void setMicrophoneMuted(bool muted) {
    _localStream?.getAudioTracks().forEach((track) {
      track.enabled = !muted;
    });
  }

  void setCameraEnabled(bool enabled) {
    unawaited(setCameraEnabledAsync(enabled));
  }

  /// Dynamically enables or disables local camera on an active call.
  /// If the call started as audio-only (no local video track yet), acquires
  /// camera media, attaches the track to RTCPeerConnection, triggers bidirectional
  /// SDP renegotiation, and notifies the remote peer.
  Future<bool> setCameraEnabledAsync(
    bool enabled, {
    bool notifyPeer = true,
    bool isUpgradeRequest = false,
  }) async {
    if (!enabled) {
      _localStream?.getVideoTracks().forEach((track) {
        track.enabled = false;
      });
      if (notifyPeer) {
        sendCallEvent('VIDEO_STATE_CHANGED', {
          'videoEnabled': false,
          'upgradeRequest': false,
        });
      }
      if (_localRenderer != null && _remoteRenderer != null) {
        onRendererReady?.call(_localRenderer!, _remoteRenderer!);
      }
      return true;
    }

    // Case 1: Already have an active local video track -> re-enable it
    final existingVideoTracks = _localStream?.getVideoTracks() ?? const [];
    if (existingVideoTracks.isNotEmpty) {
      for (final track in existingVideoTracks) {
        track.enabled = true;
      }
      if (_localRenderer != null && _localRenderer!.srcObject != _localStream) {
        _localRenderer!.srcObject = _localStream;
      }
      if (!_hasVideoNegotiated && _peerConnection != null) {
        _hasVideoNegotiated = true;
        await renegotiate();
      }
      if (notifyPeer) {
        sendCallEvent('VIDEO_STATE_CHANGED', {
          'videoEnabled': true,
          'upgradeRequest': isUpgradeRequest,
        });
      }
      if (_localRenderer != null && _remoteRenderer != null) {
        onRendererReady?.call(_localRenderer!, _remoteRenderer!);
      }
      return true;
    }

    // Case 2: Call started as audio-only -> acquire camera dynamically & renegotiate SDP!
    MediaStream? camStream;
    try {
      camStream = await navigator.mediaDevices.getUserMedia({
        'audio': false,
        'video': {
          'facingMode': 'user',
          'optional': [
            {'minWidth': '320'},
            {'minHeight': '240'},
            {'maxWidth': '1280'},
            {'maxHeight': '720'},
            {'maxFrameRate': '30'},
          ],
        },
      });
    } catch (e) {
      debugPrint('[WebRTC] Adaptive camera upgrade getUserMedia failed: $e, trying basic constraints...');
      try {
        camStream = await navigator.mediaDevices.getUserMedia({
          'audio': false,
          'video': {'facingMode': 'user'},
        });
      } catch (e2) {
        debugPrint('[WebRTC] Basic camera upgrade getUserMedia failed: $e2');
        return false;
      }
    }

    final videoTracks = camStream.getVideoTracks();
    if (videoTracks.isEmpty) {
      try {
        await camStream.dispose();
      } catch (_) {}
      return false;
    }

    final videoTrack = videoTracks.first;
    videoTrack.enabled = true;

    if (_localStream == null) {
      _localStream = camStream;
    } else {
      await _localStream!.addTrack(videoTrack);
    }

    // Bind local renderer (reset srcObject to ensure Texture updates on Android/iOS)
    if (_localRenderer != null) {
      _localRenderer!.srcObject = null;
      _localRenderer!.srcObject = _localStream;
    }

    // Attach video track to active PeerConnection & renegotiate SDP
    if (_peerConnection != null) {
      bool attachedViaExistingTransceiver = false;
      try {
        final transceivers = await _peerConnection!.getTransceivers();
        for (final t in transceivers) {
          final isVideoTransceiver =
              t.sender.track?.kind == 'video' || t.receiver.track?.kind == 'video';
          if (isVideoTransceiver) {
            await t.sender.replaceTrack(videoTrack);
            try {
              await t.setDirection(TransceiverDirection.SendRecv);
            } catch (_) {}
            attachedViaExistingTransceiver = true;
            break;
          }
        }
      } catch (e) {
        debugPrint('[WebRTC] Transceiver lookup notice: $e');
      }

      if (!attachedViaExistingTransceiver) {
        await _peerConnection!.addTrack(videoTrack, _localStream!);
      }

      _hasVideoNegotiated = true;
      await renegotiate();
    }

    if (notifyPeer) {
      sendCallEvent('VIDEO_STATE_CHANGED', {
        'videoEnabled': true,
        'upgradeRequest': isUpgradeRequest,
      });
    }

    if (_localRenderer != null && _remoteRenderer != null) {
      onRendererReady?.call(_localRenderer!, _remoteRenderer!);
    }

    debugPrint('[WebRTC] Dynamic camera upgrade succeeded & renegotiation dispatched');
    return true;
  }

  Future<void> switchCamera() async {
    final videoTracks = _localStream?.getVideoTracks();
    if (videoTracks != null && videoTracks.isNotEmpty) {
      await Helper.switchCamera(videoTracks.first);
    }
  }

  void setSpeakerphone(bool speaker) {
    Helper.setSpeakerphoneOn(speaker);
  }

  // ── Multi-Peer Full-Mesh Helpers (Group Calls) ───────────────────────────

  Future<RTCPeerConnection> _getOrCreateGroupPeer(String peerId) async {
    final existing = _groupPeerConnections[peerId];
    if (existing != null) return existing;

    final iceConfig = await _resolveIceConfiguration();
    final pc = await createPeerConnection(iceConfig);
    _groupPeerConnections[peerId] = pc;
    _groupHasRemoteDesc[peerId] = false;
    _groupPendingCandidates[peerId] = [];

    final renderer = RTCVideoRenderer();
    await renderer.initialize();
    _groupRemoteRenderers[peerId] = renderer;

    if (_localStream != null) {
      for (final track in _localStream!.getTracks()) {
        await pc.addTrack(track, _localStream!);
      }
    }

    pc.onTrack = (RTCTrackEvent event) async {
      MediaStream? stream = event.streams.isNotEmpty
          ? event.streams.first
          : _groupRemoteStreams[peerId];
      stream ??= await createLocalMediaStream('remote_$peerId');
      if (!stream.getTracks().any((t) => t.id == event.track.id)) {
        await stream.addTrack(event.track);
      }
      _groupRemoteStreams[peerId] = stream;
      if (event.track.kind == 'video') {
        _groupRemoteVideoEnabled[peerId] = true;
      }
      final r = _groupRemoteRenderers[peerId];
      if (r != null) {
        r.srcObject = null;
        r.srcObject = stream;
        onGroupPeerStreamReady?.call(peerId, r, _groupRemoteVideoEnabled[peerId] ?? false);
      }
      onCallConnected?.call();
    };

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      if (candidate.candidate != null) {
        _sendSignal('ice_candidate', {
          'callId': _currentCallId,
          'targetUserId': peerId,
          'candidate': {
            'candidate': candidate.candidate,
            'sdpMid': candidate.sdpMid,
            'sdpMLineIndex': candidate.sdpMLineIndex,
          },
        });
      }
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      _groupPeerStates[peerId] = state;
      onGroupPeerStateChanged?.call(peerId, state);
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        connectionStateNotifier.value = state;
        onCallConnected?.call();
      }
    };

    return pc;
  }

  Future<void> _createAndSendGroupOffer(String peerId) async {
    try {
      final pc = await _getOrCreateGroupPeer(peerId);
      final offer = await pc.createOffer(_offerConstraints);
      final optSdp = _optimizeSdp(offer.sdp ?? '');
      final finalOffer = RTCSessionDescription(optSdp, offer.type);
      await pc.setLocalDescription(finalOffer);
      _sendSignal('webrtc_offer', {
        'callId': _currentCallId,
        'targetUserId': peerId,
        'sdp': {'sdp': finalOffer.sdp, 'type': finalOffer.type},
      });
    } catch (e) {
      debugPrint('[WebRTC][Mesh] createOffer error for $peerId: $e');
    }
  }

  Future<void> _handleGroupRemoteOffer(String peerId, RTCSessionDescription offer) async {
    try {
      final pc = await _getOrCreateGroupPeer(peerId);
      await pc.setRemoteDescription(offer);
      _groupHasRemoteDesc[peerId] = true;
      final queued = _groupPendingCandidates[peerId] ?? const [];
      for (final c in queued) {
        await pc.addCandidate(c).catchError((_) {});
      }
      _groupPendingCandidates[peerId]?.clear();
      final answer = await pc.createAnswer(_offerConstraints);
      final optSdp = _optimizeSdp(answer.sdp ?? '');
      final finalAnswer = RTCSessionDescription(optSdp, answer.type);
      await pc.setLocalDescription(finalAnswer);
      _sendSignal('webrtc_answer', {
        'callId': _currentCallId,
        'targetUserId': peerId,
        'sdp': {'sdp': finalAnswer.sdp, 'type': finalAnswer.type},
      });
    } catch (e) {
      debugPrint('[WebRTC][Mesh] handleOffer error for $peerId: $e');
    }
  }

  Future<void> _handleGroupRemoteAnswer(String peerId, RTCSessionDescription answer) async {
    final pc = _groupPeerConnections[peerId];
    if (pc == null) return;
    try {
      await pc.setRemoteDescription(answer);
      _groupHasRemoteDesc[peerId] = true;
      final queued = _groupPendingCandidates[peerId] ?? const [];
      for (final c in queued) {
        await pc.addCandidate(c).catchError((_) {});
      }
      _groupPendingCandidates[peerId]?.clear();
    } catch (e) {
      debugPrint('[WebRTC][Mesh] handleAnswer error for $peerId: $e');
    }
  }

  Future<void> _handleGroupRemoteIceCandidate(String peerId, RTCIceCandidate candidate) async {
    final pc = _groupPeerConnections[peerId];
    if (pc == null || !(_groupHasRemoteDesc[peerId] ?? false)) {
      _groupPendingCandidates.putIfAbsent(peerId, () => []).add(candidate);
      return;
    }
    try {
      await pc.addCandidate(candidate);
    } catch (_) {}
  }

  Future<void> _disposeGroupPeer(String peerId) async {
    try {
      await _groupPeerConnections.remove(peerId)?.close();
    } catch (_) {}
    try {
      await _groupRemoteStreams.remove(peerId)?.dispose();
    } catch (_) {}
    try {
      await _groupRemoteRenderers.remove(peerId)?.dispose();
    } catch (_) {}
    _groupPendingCandidates.remove(peerId);
    _groupHasRemoteDesc.remove(peerId);
    _groupRemoteVideoEnabled.remove(peerId);
    _groupPeerStates.remove(peerId);
  }

  /// Queries real WebRTC transport stats (bytesSent + bytesReceived) across active peer connections.
  Future<({int bytesSent, int bytesReceived})> getTransferredBytes() async {
    int sent = 0;
    int received = 0;
    final pcs = <RTCPeerConnection>[
      if (_peerConnection != null) _peerConnection!,
      ..._groupPeerConnections.values,
    ];
    for (final pc in pcs) {
      try {
        final reports = await pc.getStats();
        for (final report in reports) {
          final v = report.values;
          if (report.type == 'outbound-rtp') {
            sent += int.tryParse('${v['bytesSent'] ?? 0}') ?? 0;
          } else if (report.type == 'inbound-rtp') {
            received += int.tryParse('${v['bytesReceived'] ?? 0}') ?? 0;
          }
        }
      } catch (_) {}
    }
    return (bytesSent: sent, bytesReceived: received);
  }

  // ── Cleanup ───────────────────────────────────────────────────────────────

  Future<void> dispose() async {
    debugPrint('[WebRTC] Disposing WebRTC...');
    _wsReconnectTimer?.cancel();
    _wsPingTimer?.cancel();
    _wsConnected = false;
    _currentCallId = null;
    _remoteUserId = null;
    _isGroupMode = false;
    _hasRemoteDescription = false;
    _pendingIceCandidates.clear();
    _processedSignalKeys.clear();
    _offerSent = false;
    _isInitializing = false;
    _isNegotiating = false;
    _renegotiationPending = false;
    _hasVideoNegotiated = false;
    _remoteVideoEnabled = false;
    _eventSeq = 0;
    _lastProcessedOfferSdp = null;
    _lastProcessedAnswerSdp = null;
    _localDescription = null;
    _pendingRemoteOffer = null;

    for (final peerId in List<String>.from(_groupPeerConnections.keys)) {
      await _disposeGroupPeer(peerId);
    }

    try {
      await _ws?.close();
      _ws = null;
    } catch (_) {}

    try {
      _localStream?.getTracks().forEach((t) => t.stop());
      await _localStream?.dispose();
      _localStream = null;
    } catch (_) {}

    try {
      _remoteStream?.getTracks().forEach((t) => t.stop());
      await _remoteStream?.dispose();
      _remoteStream = null;
    } catch (_) {}

    try {
      await _peerConnection?.close();
      await _peerConnection?.dispose();
      _peerConnection = null;
    } catch (_) {}

    try {
      await _localRenderer?.dispose();
      await _remoteRenderer?.dispose();
      _localRenderer = null;
      _remoteRenderer = null;
    } catch (_) {}

    debugPrint('[WebRTC] Disposed completely');
  }

  RTCVideoRenderer? get localRenderer => _localRenderer;
  RTCVideoRenderer? get remoteRenderer => _remoteRenderer;
}

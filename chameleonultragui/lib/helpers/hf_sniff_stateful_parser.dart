part of 'hf_sniff.dart';

/// SELECT with a UID part. Longer frames that start with the same bytes are
/// write data, not commands.
bool _isSelectFrame(HfSniffFrame frame) {
  final data = frame.data;
  return frame.isReaderToCard &&
      data.length >= 6 &&
      data.length <= 9 &&
      (data[0] == 0x93 || data[0] == 0x95 || data[0] == 0x97) &&
      data[1] == 0x70;
}

/// Simple, testable HF (ISO14443-A) passive family inference function.
/// Returns the inferred family name (empty string means unknown/not inferred).
String inferHfCardFamily(List<HfSniffFrame> frames) {
  int? atqa;
  int? sak;
  for (int i = 0; i < frames.length; i++) {
    final frame = frames[i];
    final data = frame.data;
    if (data.isEmpty) continue;

    if (frame.isCardToReader && data.length >= 3 && i > 0) {
      final prev = frames[i - 1];
      if (prev.isReaderToCard &&
          (prev.data.length == 1 || prev.data.length == 3) &&
          prev.data[0] == 0x60) {
        final hw = data[2];
        if (hw == 0x03) return 'MIFARE Ultralight EV1/Ultralight';
        if (hw == 0x04) return 'NTAG21x';
      }
      if (prev.isReaderToCard && prev.data.isNotEmpty && prev.data[0] == 0x1A) {
        return 'MIFARE Ultralight C';
      }
    }

    if (frame.isCardToReader &&
        frame.bitLength == 16 &&
        data.length == 2 &&
        !_atqaBlockedFirstBytes.contains(data[0])) {
      atqa = data[0] | (data[1] << 8);
    }

    if (frame.isCardToReader &&
        // Another command's 3-byte reply is no SAK. Card-only captures have
        // no reader frame to check.
        (i == 0 ||
            frames[i - 1].isCardToReader ||
            _isSelectFrame(frames[i - 1])) &&
        ((frame.bitLength == 8 && data.length == 1) ||
            (frame.bitLength == 24 && data.length == 3))) {
      // Skip intermediate cascade SAK (bit 2 set) so final SAK wins.
      if ((data[0] & 0x04) == 0) {
        sak = data[0];
      }
    }
  }

  if (sak != null) {
    if (sak == 0x08) return 'MIFARE Classic 1K';
    if (sak == 0x18) return 'MIFARE Classic 4K';
    if (sak == 0x09) return 'MIFARE Mini';
    if (sak == 0x00 && (atqa == 0x4400 || atqa == 0x0044)) {
      // Ultralight family or NTAG/C: continue searching for characteristic commands
      for (int i = 0; i < frames.length; i++) {
        final f = frames[i];
        if (f.isReaderToCard &&
            (f.data.length == 1 || f.data.length == 3) &&
            f.data[0] == 0x60) {
          if (i + 1 < frames.length) {
            final resp = frames[i + 1];
            if (resp.isCardToReader && resp.data.length >= 3) {
              final hw = resp.data[2];
              if (hw == 0x03) return 'MIFARE Ultralight EV1/Ultralight';
              if (hw == 0x04) return 'NTAG21x';
            }
          }
        }
        if (f.isReaderToCard && f.data.isNotEmpty && f.data[0] == 0x1A) {
          return 'MIFARE Ultralight C';
        }
      }
      return 'MIFARE Ultralight (family)';
    }
  }

  return '';
}

enum HfParserState { powerOff, idle, ready, active, halt }

enum PendingUltralightCommand {
  getVersion,
  read,
  fastRead,
  write,
  compatWrite,
  compatWriteData,
  pwdAuth,
  readCnt,
  incrCnt,
  checkTearing,
  readSig,
}

class HfParserContext {
  HfParserState state = HfParserState.powerOff;
  String uid = '';
  final List<int> uidParts = [];
  int? atqa;
  int? sak;
  String family = '';
  bool probableUltralight = false;
  bool probableUltralightEv1 = false;
  PendingUltralightCommand? pendingUlCommand;
  int? pendingPage;
  int? pendingEndPage;
  int? pendingCounter;
  String? pendingAnticollLevel;
  int? totalPages;

  /// Set by RATS until the card is halted or polled again. ISO-DEP block bytes such as
  /// 0x1A and 0x1B then look like Ultralight commands, but cannot be any.
  bool isoDep = false;

  void reset() {
    state = HfParserState.powerOff;
    uid = '';
    uidParts.clear();
    atqa = null;
    sak = null;
    family = '';
    probableUltralight = false;
    probableUltralightEv1 = false;
    pendingUlCommand = null;
    pendingPage = null;
    pendingEndPage = null;
    pendingCounter = null;
    pendingAnticollLevel = null;
    totalPages = null;
    isoDep = false;
  }

  @override
  String toString() =>
      'HfParserContext(state=$state, uid=$uid, family=$family)';
}

class StatefulHfParser {
  final HfParserContext ctx = HfParserContext();
  bool _expectNt = false;
  bool _expectNrAr = false;
  bool _expectAt = false;
  bool _authenticated = false;
  String? _lastAuthKeyType;
  int? _lastAuthBlock;

  bool get _isMifareClassicFamily =>
      ctx.family.startsWith('MIFARE Classic') || ctx.family == 'MIFARE Mini';

  void reset() {
    ctx.reset();
    _clearAuthState();
  }

  void _clearAuthState() {
    _expectNt = false;
    _expectNrAr = false;
    _expectAt = false;
    _authenticated = false;
    _lastAuthKeyType = null;
    _lastAuthBlock = null;
  }

  void _clearPendingUlCommand() {
    ctx.pendingUlCommand = null;
    ctx.pendingPage = null;
    ctx.pendingEndPage = null;
    ctx.pendingCounter = null;
  }

  bool _isHaltFrame(HfSniffFrame frame) {
    final data = frame.data;
    return frame.isReaderToCard &&
        (data.length == 2 || data.length == 4) &&
        data[0] == 0x50 &&
        data[1] == 0x00;
  }

  void feedFrame(HfSniffFrame frame) {
    final data = frame.data;
    if (data.isEmpty) return;

    // Detect REQA / WUPA (7-bit short frame, or 8-bit in Proxmark traces
    // where short-frame bit count is not encoded in the parity byte)
    if (frame.isReaderToCard &&
        data.length == 1 &&
        (frame.rawBitLength == 7 || frame.bitLength == 8) &&
        (data[0] == 0x26 || data[0] == 0x52)) {
      ctx.state = HfParserState.idle;
      _clearAuthState();
      _clearPendingUlCommand();
      ctx.uid = '';
      ctx.uidParts.clear();
      ctx.atqa = null;
      ctx.sak = null;
      ctx.family = '';
      ctx.probableUltralight = false;
      ctx.probableUltralightEv1 = false;
      ctx.pendingAnticollLevel = null;
      ctx.totalPages = null;
      ctx.isoDep = false;
      return;
    }

    // ATQA (2-byte card->reader response in idle state)
    if (frame.isCardToReader &&
        frame.bitLength == 16 &&
        data.length == 2 &&
        ctx.state == HfParserState.idle) {
      if (_atqaBlockedFirstBytes.contains(data[0])) {
        return;
      }
      ctx.atqa = data[0] | (data[1] << 8);
      ctx.state = HfParserState.ready;
      return;
    }

    // SAK (1-byte without CRC or 3-byte with CRC, gated to ready state so
    // ISO-DEP 3-byte R(ACK) frames in active state are not misread as SAK)
    if (frame.isCardToReader &&
        ctx.state == HfParserState.ready &&
        ((frame.bitLength == 8 && data.length == 1) ||
            (frame.bitLength == 24 && data.length == 3))) {
      ctx.sak = data[0];
      if ((data[0] & 0x04) == 0) {
        ctx.uid = _composeUid();
        ctx.state = HfParserState.active;
      } else {
        ctx.state = HfParserState.ready;
      }
      ctx.family = _inferFamilyFromContext();
      return;
    }

    // SELECT with UID
    if (_isSelectFrame(frame)) {
      final level = data[0] == 0x93 ? 'CL1' : (data[0] == 0x95 ? 'CL2' : 'CL3');
      final uidPart = (data[2] == 0x88)
          ? data.sublist(3, 6)
          : data.sublist(2, 6);
      _storeUidPart(level, uidPart);
      ctx.uid = '';
      ctx.pendingAnticollLevel = level;
      ctx.state = HfParserState.ready;
      return;
    }

    // HLTA (50 00 with or without 2-byte CRC)
    if (_isHaltFrame(frame)) {
      ctx.state = HfParserState.halt;
      ctx.isoDep = false;
      _clearAuthState();
      _clearPendingUlCommand();
      return;
    }

    // RATS (E0 + parameter byte, with or without 2-byte CRC)
    if (!_authenticated &&
        frame.isReaderToCard &&
        (data.length == 2 || data.length == 4) &&
        data[0] == 0xE0) {
      ctx.isoDep = true;
    }
  }

  String _inferFamilyFromContext() {
    final atqa = ctx.atqa;
    final sak = ctx.sak;
    if (sak == null) return '';

    if (sak == 0x08) return 'MIFARE Classic 1K';
    if (sak == 0x18) return 'MIFARE Classic 4K';
    if (sak == 0x09) return 'MIFARE Mini';

    if (sak == 0x00 && (atqa == 0x4400 || atqa == 0x0044)) {
      return 'MIFARE Ultralight (family)';
    }

    return '';
  }

  void _storeUidPart(String level, List<int> uidPart) {
    final bytes = List<int>.from(uidPart);
    switch (level) {
      case 'CL1':
        if (ctx.uidParts.isEmpty) {
          ctx.uidParts.addAll(bytes);
        } else {
          ctx.uidParts
            ..clear()
            ..addAll(bytes);
        }
        break;
      case 'CL2':
        if (ctx.uidParts.length <= 3) {
          if (ctx.uidParts.length < 3) {
            ctx.uidParts
              ..clear()
              ..addAll(bytes);
          } else {
            ctx.uidParts.addAll(bytes);
          }
        } else {
          ctx.uidParts
            ..removeRange(3, ctx.uidParts.length)
            ..addAll(bytes);
        }
        break;
      case 'CL3':
        if (ctx.uidParts.length <= 6) {
          if (ctx.uidParts.length < 6) {
            ctx.uidParts
              ..clear()
              ..addAll(bytes);
          } else {
            ctx.uidParts.addAll(bytes);
          }
        } else {
          ctx.uidParts
            ..removeRange(6, ctx.uidParts.length)
            ..addAll(bytes);
        }
        break;
    }
  }

  String _composeUid() {
    if (ctx.uidParts.isEmpty) return '';
    return _hexUpper(Uint8List.fromList(ctx.uidParts));
  }

  String annotateFrame(HfSniffFrame frame) {
    final data = frame.data;
    if (data.isEmpty) return '';

    final isHaltFrame = _isHaltFrame(frame);

    // MIFARE Classic in authenticated state: treat all frames except HALT as encrypted
    if (_authenticated && !isHaltFrame) {
      final family = ctx.family.isEmpty ? '' : '[${ctx.family}] ';
      return '${family}MIFARE Classic Encrypted (0x${data[0].toRadixString(16).padLeft(2, '0').toLowerCase()})';
    }

    String label = '';

    if (frame.isReaderToCard) {
      // Classic AUTH(1) (0x60 / 0x61) when 4-byte frame (cmd + block + 2-byte CRC)
      if (frame.bitLength == 32 &&
          data.length == 4 &&
          (data[0] == 0x60 || data[0] == 0x61)) {
        _clearPendingUlCommand();
        _lastAuthKeyType = data[0] == 0x60 ? 'A' : 'B';
        _lastAuthBlock = data[1];
        _expectNt = true;
        _expectNrAr = false;
        _expectAt = false;
        label =
            'MIFARE Classic AUTH(1) Key$_lastAuthKeyType block=0x${_lastAuthBlock!.toRadixString(16).padLeft(2, '0').toUpperCase()} ($_lastAuthBlock)';
      }
      // Classic AUTH(2) Reader Response (NR||AR) when a valid 64-bit frame follows AUTH(1)
      else if (_expectNrAr && frame.bitLength == 64 && data.length == 8) {
        label =
            'MIFARE Classic AUTH(2) Reader Response (NR||AR): NR=${_hexUpper(Uint8List.fromList(data.sublist(0, 4)), spaced: false)}  AR=${_hexUpper(Uint8List.fromList(data.sublist(4, 8)), spaced: false)}';
        _expectNrAr = false;
        _expectAt = true;
      } else {
        _expectNt = false;
        _expectNrAr = false;
        _expectAt = false;
        final decoded = _decodeHf14aFrameWithContext(frame);
        label = decoded.isNotEmpty ? decoded : '';
      }
    } else {
      // Card to reader responses
      if (_expectNt && frame.bitLength == 32 && data.length == 4) {
        label =
            'MIFARE Classic AUTH(1) Card Response (NT): NT=${_hexUpper(data, spaced: false)}';
        _expectNt = false;
        _expectNrAr = true;
      }
      // AUTH(2) Card Response (AT) - can be 32-bit (4 bytes) or 28-bit (3-4 bytes)
      else if (_expectAt &&
          (frame.bitLength == 32 || frame.bitLength == 28) &&
          (data.length == 4 || data.length == 3)) {
        label =
            'MIFARE Classic AUTH(2) Card Response (AT): AT=${_hexUpper(data, spaced: false)}';
        _expectAt = false;
        _authenticated = true;
      } else {
        _expectNt = false;
        _expectNrAr = false;
        _expectAt = false;
        final decoded = _decodeHf14aFrameWithContext(frame);
        label = decoded.isNotEmpty ? decoded : '';
      }
    }

    // Prefix with family if known
    final family = ctx.family.isEmpty ? '' : '[${ctx.family}] ';
    return '$family$label';
  }

  String _hexUpper(Uint8List data, {bool spaced = true}) =>
      _hex(data, spaced: spaced).toUpperCase();

  int _bytesToIntLe(Uint8List bytes) {
    var value = 0;
    for (int i = bytes.length - 1; i >= 0; i--) {
      value = (value << 8) | bytes[i];
    }
    return value;
  }

  HfParserContext parseAll(List<HfSniffFrame> frames) {
    reset();
    for (final f in frames) {
      feedFrame(f);
    }
    final inferred = inferHfCardFamily(frames);
    if (inferred.isNotEmpty &&
        (ctx.family.isEmpty || ctx.family.endsWith('(family)'))) {
      ctx.family = inferred;
    }
    return ctx;
  }

  String _decodeHf14aFrameWithContext(HfSniffFrame frame) {
    final data = frame.data;
    if (data.isEmpty) return _decodeHf14aFrame(frame);

    if (frame.isReaderToCard) {
      if (data.length >= 2 &&
          (data[0] == 0x93 || data[0] == 0x95 || data[0] == 0x97)) {
        ctx.pendingAnticollLevel = data[0] == 0x93
            ? 'CL1'
            : (data[0] == 0x95 ? 'CL2' : 'CL3');
      }
      final ulLabel = _decodeUltralightReaderCommand(frame);
      if (ulLabel != null) return ulLabel;
      // Any other reader command supersedes an unanswered Ultralight command.
      _clearPendingUlCommand();
    } else {
      final ulLabel = _decodeUltralightCardResponse(frame);
      if (ulLabel != null) return ulLabel;

      if (frame.bitLength == 40 && data.length == 5) {
        final level = ctx.pendingAnticollLevel ?? 'CL1';
        final calc = data[0] ^ data[1] ^ data[2] ^ data[3];
        final uid = _hexUpper(
          Uint8List.fromList(data.sublist(0, 4)),
          spaced: false,
        );
        if (calc == data[4]) {
          return 'ANTICOLL $level response: UID=$uid  BCC=0x${data[4].toRadixString(16).padLeft(2, '0').toUpperCase()} (OK)';
        }
        return 'ANTICOLL-like $level: UID=$uid  BCC=0x${data[4].toRadixString(16).padLeft(2, '0').toUpperCase()}';
      }
    }

    return _decodeHf14aFrame(frame);
  }

  String? _decodeUltralightReaderCommand(HfSniffFrame frame) {
    final data = frame.data;
    if (data.isEmpty || ctx.isoDep) return null;
    final b0 = data[0];

    if (ctx.pendingUlCommand == PendingUltralightCommand.compatWrite &&
        (data.length == 16 || data.length == 18)) {
      final page = ctx.pendingPage ?? -1;
      final hasCrc = data.length == 18;
      final payload = hasCrc ? data.sublist(0, 16) : data;
      final crcSuffix = hasCrc
          ? ' crc=${_hexUpper(Uint8List.fromList(data.sublist(16, 18)), spaced: false)}'
          : '';
      ctx.pendingUlCommand = PendingUltralightCommand.compatWriteData;
      return 'UL COMPAT_WRITE DATA page=$page data=${_hexUpper(Uint8List.fromList(payload))}$crcSuffix';
    }

    if (b0 == 0x60 && (data.length == 1 || data.length == 3)) {
      ctx.probableUltralight = true;
      ctx.probableUltralightEv1 = true;
      ctx.pendingUlCommand = PendingUltralightCommand.getVersion;
      return 'UL EV1 GET_VERSION';
    }
    if (b0 == 0x30 && data.length >= 2 && !_isMifareClassicFamily) {
      final page = data[1];
      ctx.probableUltralight = true;
      ctx.pendingUlCommand = PendingUltralightCommand.read;
      ctx.pendingPage = page;
      return 'UL READ  page=$page';
    }
    if (b0 == 0x3A && data.length >= 3) {
      final start = data[1];
      final end = data[2];
      ctx.probableUltralight = true;
      ctx.pendingUlCommand = PendingUltralightCommand.fastRead;
      ctx.pendingPage = start;
      ctx.pendingEndPage = end;
      return 'UL FAST_READ start=$start end=$end';
    }
    if (b0 == 0xA2 && data.length >= 6) {
      final page = data[1];
      final payload = _hexUpper(Uint8List.fromList(data.sublist(2, 6)));
      ctx.probableUltralight = true;
      ctx.pendingUlCommand = PendingUltralightCommand.write;
      ctx.pendingPage = page;
      return 'UL WRITE page=$page data=$payload';
    }
    if (b0 == 0xA0 && data.length >= 2 && !_isMifareClassicFamily) {
      final page = data[1];
      ctx.probableUltralight = true;
      ctx.pendingUlCommand = PendingUltralightCommand.compatWrite;
      ctx.pendingPage = page;
      return 'UL COMPAT_WRITE page=$page';
    }
    if (b0 == 0x1B && data.length >= 5) {
      ctx.probableUltralight = true;
      ctx.probableUltralightEv1 = true;
      ctx.pendingUlCommand = PendingUltralightCommand.pwdAuth;
      return 'UL EV1 PWD_AUTH pwd=${_hexUpper(Uint8List.fromList(data.sublist(1, 5)))}';
    }
    if (b0 == 0x39 && data.length >= 2) {
      ctx.probableUltralight = true;
      ctx.probableUltralightEv1 = true;
      ctx.pendingUlCommand = PendingUltralightCommand.readCnt;
      ctx.pendingCounter = data[1];
      return 'UL EV1 READ_CNT counter=${data[1]}';
    }
    if (b0 == 0xA5 && data.length >= 6) {
      ctx.probableUltralight = true;
      ctx.probableUltralightEv1 = true;
      ctx.pendingUlCommand = PendingUltralightCommand.incrCnt;
      ctx.pendingCounter = data[1];
      final value = _bytesToIntLe(Uint8List.fromList(data.sublist(2, 5)));
      return 'UL EV1 INCR_CNT counter=${data[1]} inc=$value';
    }
    if (b0 == 0x3E && data.length >= 2) {
      ctx.probableUltralight = true;
      ctx.probableUltralightEv1 = true;
      ctx.pendingUlCommand = PendingUltralightCommand.checkTearing;
      ctx.pendingCounter = data[1];
      return 'UL EV1 CHECK_TEARING_EVENT counter=${data[1]}';
    }
    if (b0 == 0x3C) {
      ctx.probableUltralight = true;
      ctx.probableUltralightEv1 = true;
      ctx.pendingUlCommand = PendingUltralightCommand.readSig;
      return 'UL EV1 READ_SIG';
    }
    return null;
  }

  String? _decodeUltralightCardResponse(HfSniffFrame frame) {
    final data = frame.data;
    if (data.isEmpty) return null;

    if (frame.bitLength == 4 && data.isNotEmpty) {
      final code = data[0] & 0x0F;
      final pending = ctx.pendingUlCommand;
      if (_isMifareClassicFamily) {
        _clearPendingUlCommand();
        if (code == 0xA) {
          return 'ACK';
        }
        return 'NAK/4bit response code=0x${code.toRadixString(16).toUpperCase()}';
      }
      if (code == 0xA) {
        final pendingName = pending?.name ?? 'unknown';
        // Keep compatWrite pending after the first ACK so the 16-byte payload step matches.
        if (pending != PendingUltralightCommand.compatWrite) {
          _clearPendingUlCommand();
        }
        return 'UL ACK (for $pendingName)';
      }
      _clearPendingUlCommand();
      return 'UL NAK/4bit response code=0x${code.toRadixString(16).toUpperCase()}';
    }

    final pending = ctx.pendingUlCommand;
    if (pending == PendingUltralightCommand.read) {
      final page = ctx.pendingPage ?? -1;
      _clearPendingUlCommand();
      final expected = page >= 0 ? 16 : -1;
      final hasTrailingCrc =
          expected >= 0 && data.length >= 2 && data.length == expected + 2;
      final decodeData = hasTrailingCrc
          ? data.sublist(0, data.length - 2)
          : data;
      final dataHex = _hexUpper(Uint8List.fromList(decodeData));
      final crcSuffix = hasTrailingCrc
          ? ' crc=${_hexUpper(Uint8List.fromList(data.sublist(data.length - 2)), spaced: false)}'
          : '';
      final totalPages = ctx.totalPages;
      final decoded = _decodeUlReadPages(
        page,
        Uint8List.fromList(decodeData),
        totalPages: totalPages,
      );
      if (decodeData.length == 16) {
        if (page >= 0) {
          if (totalPages != null && totalPages > 0 && page + 3 >= totalPages) {
            final wrappedPages = List<int>.generate(
              4,
              (i) => (page + i) % totalPages,
            ).join(',');
            return 'UL READ RESP pages=$wrappedPages len=${data.length} data=$dataHex$crcSuffix decoded=$decoded';
          }
          final lastPage = page + 3;
          return 'UL READ RESP pages=$page-$lastPage len=${data.length} data=$dataHex$crcSuffix decoded=$decoded';
        }
        return 'UL READ RESP len=${data.length} data=$dataHex$crcSuffix decoded=$decoded';
      }
      return 'UL READ RESP? len=${data.length} data=$dataHex$crcSuffix decoded=$decoded';
    }

    if (pending == PendingUltralightCommand.fastRead) {
      final start = ctx.pendingPage ?? -1;
      final end = ctx.pendingEndPage ?? -1;
      _clearPendingUlCommand();
      final expected = (start >= 0 && end >= start)
          ? (end - start + 1) * 4
          : -1;
      final hasTrailingCrc =
          expected >= 0 && data.length >= 2 && data.length == expected + 2;
      final decodeData = hasTrailingCrc
          ? data.sublist(0, data.length - 2)
          : data;
      final dataHex = _hexUpper(Uint8List.fromList(decodeData));
      final crcSuffix = hasTrailingCrc
          ? ' crc=${_hexUpper(Uint8List.fromList(data.sublist(data.length - 2)), spaced: false)}'
          : '';
      final decoded = _decodeUlReadPages(start, Uint8List.fromList(decodeData));
      if (start >= 0 && end >= start) {
        return 'UL FAST_READ RESP pages=$start-$end len=${data.length} expected=$expected data=$dataHex$crcSuffix decoded=$decoded';
      }
      return 'UL FAST_READ RESP len=${data.length} data=$dataHex$crcSuffix decoded=$decoded';
    }

    if (pending == PendingUltralightCommand.getVersion) {
      _clearPendingUlCommand();
      if (data.length >= 8) {
        ctx.probableUltralightEv1 = true;
        final versionFamily = data[2] == 0x04
            ? 'NTAG21x'
            : (data[2] == 0x03 ? 'MIFARE Ultralight EV1/Ultralight' : '');
        if (versionFamily.isNotEmpty) {
          ctx.family = versionFamily;
        }
        ctx.totalPages = _ultralightPagesFromStorageSize(data[6]);
        return 'UL EV1 VERSION vendor=0x${data[1].toRadixString(16).padLeft(2, '0').toUpperCase()} type=0x${data[2].toRadixString(16).padLeft(2, '0').toUpperCase()} sub=0x${data[3].toRadixString(16).padLeft(2, '0').toUpperCase()} ver=${data[4]}.${data[5]} size=0x${data[6].toRadixString(16).padLeft(2, '0').toUpperCase()} proto=0x${data[7].toRadixString(16).padLeft(2, '0').toUpperCase()}';
      }
      return 'UL EV1 VERSION RESP? len=${data.length}';
    }

    if (pending == PendingUltralightCommand.pwdAuth) {
      _clearPendingUlCommand();
      if (data.length >= 2) {
        return 'UL EV1 PWD_AUTH RESP PACK=${_hexUpper(Uint8List.fromList(data.sublist(0, 2)))}';
      }
      return 'UL EV1 PWD_AUTH RESP? len=${data.length}';
    }

    if (pending == PendingUltralightCommand.readCnt) {
      final counter = ctx.pendingCounter ?? -1;
      _clearPendingUlCommand();
      if (data.length == 5) {
        final counterBytes = Uint8List.fromList(data.sublist(0, 3));
        final value = _bytesToIntLe(counterBytes);
        final crcSuffix =
            ' crc=${_hexUpper(Uint8List.fromList(data.sublist(3, 5)), spaced: false)}';
        return 'UL EV1 READ_CNT RESP counter=$counter value=$value$crcSuffix';
      }
      if (data.length == 3) {
        final value = _bytesToIntLe(Uint8List.fromList(data));
        return 'UL EV1 READ_CNT RESP counter=$counter value=$value';
      }
      return 'UL EV1 READ_CNT RESP? len=${data.length}';
    }

    if (pending == PendingUltralightCommand.checkTearing) {
      final counter = ctx.pendingCounter ?? -1;
      _clearPendingUlCommand();
      if (data.isNotEmpty) {
        return 'UL EV1 CHECK_TEARING_EVENT RESP counter=$counter value=0x${data[0].toRadixString(16).padLeft(2, '0').toUpperCase()}';
      }
      return 'UL EV1 CHECK_TEARING_EVENT RESP? len=${data.length}';
    }

    if (pending == PendingUltralightCommand.readSig) {
      _clearPendingUlCommand();
      if (data.length >= 32) {
        return 'UL EV1 SIGNATURE RESP len=${data.length}';
      }
      return 'UL EV1 SIGNATURE RESP? len=${data.length}';
    }

    if (pending == PendingUltralightCommand.write ||
        pending == PendingUltralightCommand.incrCnt ||
        pending == PendingUltralightCommand.compatWriteData) {
      _clearPendingUlCommand();
      if (data.length == 1 && data[0] == 0x0A) return 'UL ACK';
    }

    return null;
  }

  int? _ultralightPagesFromStorageSize(int storageSize) {
    return switch (storageSize) {
      0x0B => 20, // MF0UL11 / NTAG210
      0x0E => 41, // MF0UL21 / NTAG212
      0x0F => 45, // NTAG213
      0x11 => 135, // NTAG215
      0x13 => 231, // NTAG216
      _ => null,
    };
  }

  String _decodeUlReadPages(
    int startPage,
    Uint8List data, {
    int? totalPages,
  }) {
    if (data.isEmpty) return '';

    String? tryAscii(Uint8List pageBytes) {
      if (pageBytes.isEmpty) return null;
      int printable = 0;
      for (final b in pageBytes) {
        if ((b >= 32 && b <= 126) || b == 9 || b == 10 || b == 13) printable++;
      }
      final ratio = printable / pageBytes.length;
      if (ratio >= 0.75) {
        try {
          final s = String.fromCharCodes(pageBytes);
          return s.replaceAll('\r', '\\r').replaceAll('\n', '\\n');
        } catch (_) {
          return null;
        }
      }
      return null;
    }

    final pages = <Uint8List>[];
    for (int i = 0; i < data.length; i += 4) {
      pages.add(
        Uint8List.fromList(
          data.sublist(i, i + 4 > data.length ? data.length : i + 4),
        ),
      );
    }

    final entries = <Map<String, dynamic>>[];
    for (int i = 0; i < pages.length; i++) {
      final rawPnum = (startPage >= 0) ? (startPage + i) : i;
      final pnum = (startPage >= 0 && totalPages != null && totalPages > 0)
          ? (rawPnum % totalPages)
          : rawPnum;
      final pbytes = pages[i];
      final ascii = tryAscii(pbytes);
      final hex = _hexUpper(pbytes);
      entries.add({'pnum': pnum, 'bytes': pbytes, 'ascii': ascii, 'hex': hex});
    }

    final parts = <String>[];
    int idx = 0;
    while (idx < entries.length) {
      final e = entries[idx];
      final pnum = e['pnum'] as int;
      final pbytes = e['bytes'] as Uint8List;
      final ascii = e['ascii'] as String?;
      final hex = e['hex'] as String;

      if (pnum >= 0 && pnum <= 3) {
        final bcols = pbytes
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join(':')
            .toUpperCase();
        String desc;
        if (pbytes.length < 4) {
          desc = 'data=$hex';
        } else if (pnum == 0) {
          desc =
              'UID0-2=${_hexUpper(Uint8List.fromList(pbytes.sublist(0, 3)), spaced: false)} BCC0=0x${pbytes[3].toRadixString(16).padLeft(2, '0').toUpperCase()}';
        } else if (pnum == 1) {
          desc = 'UID3-6=${_hexUpper(pbytes, spaced: false)}';
        } else if (pnum == 2) {
          desc =
              'BCC1=0x${pbytes[0].toRadixString(16).padLeft(2, '0').toUpperCase()} internal=${_hexUpper(Uint8List.fromList(pbytes.sublist(1, 2)))} LOCK0=0x${pbytes[2].toRadixString(16).padLeft(2, '0').toUpperCase()} LOCK1=0x${pbytes[3].toRadixString(16).padLeft(2, '0').toUpperCase()}';
        } else {
          desc = 'OTP0-3=${_hexUpper(pbytes)}';
        }
        parts.add('page $pnum: $bcols ($desc)');
        idx++;
        continue;
      }

      if (pnum >= 4 && ascii != null) {
        final runStartPage = pnum;
        final asciiParts = [ascii];
        final hexParts = [hex];
        int idx2 = idx + 1;
        while (idx2 < entries.length) {
          final next = entries[idx2];
          final nextPnum = next['pnum'] as int;
          final nextAscii = next['ascii'] as String?;
          final nextHex = next['hex'] as String;
          if (nextPnum == (entries[idx2 - 1]['pnum'] as int) + 1 &&
              nextAscii != null) {
            asciiParts.add(nextAscii);
            hexParts.add(nextHex);
            idx2++;
            continue;
          }
          break;
        }
        final endPage = entries[idx2 - 1]['pnum'] as int;
        final joinedAscii = asciiParts.join();
        if (endPage == runStartPage) {
          parts.add(
            'page $runStartPage: user="$joinedAscii" hex=${hexParts.join(' ')}',
          );
        } else {
          parts.add(
            'pages $runStartPage-$endPage: user="$joinedAscii" hex=${hexParts.join(' ')}',
          );
        }
        idx = idx2;
        continue;
      }

      parts.add('page $pnum: data=$hex');
      idx++;
    }

    return parts.join('; ');
  }
}

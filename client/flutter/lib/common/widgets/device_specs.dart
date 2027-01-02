// "Info": the system, processor, graphics, memory and app version of a device. Every device looks itself up
// once when it starts (`src/specs.rs`) and tells it to devices that it knows and to the members of its rooms.

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../models/link_model.dart';
import '../../utils/ping.dart' show LinkAskFn;
import '../../utils/tv.dart';
import 'glass.dart';

/// It comes from another device, so nothing in it is taken as it is.
class DeviceSpecs {
  final String os, build, cpu, ramKind, version;
  final int cores, threads, cpuMhz, ram, modules, eachModule, ramMhz, cl;
  final bool? hasBattery;
  final int? batteryPercent;
  final bool charging;
  final List<({String name, int vram, bool shared})> gpus;

  static String _text(dynamic v) {
    final s = v is String
        ? v.replaceAll(RegExp(r'[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]'), ' ').trim()
        : '';
    return s.length > 120 ? s.substring(0, 120) : s;
  }

  static int _number(dynamic v) => v is int && v > 0 ? v : 0;
  static int? _percent(dynamic v) => v is int && v >= 0 && v <= 100 ? v : null;
  static Map _map(dynamic v) => v is Map ? v : const {};

  DeviceSpecs(Map j)
      : os = _text(j['os']),
        build = _text(j['build']),
        version = _text(j['version']),
        cpu = _text(_map(j['cpu'])['name']),
        cores = _number(_map(j['cpu'])['cores']),
        threads = _number(_map(j['cpu'])['threads']),
        cpuMhz = _number(_map(j['cpu'])['mhz']),
        gpus = [
          for (final g in (j['gpus'] is List ? j['gpus'] as List : const [])
              .whereType<Map>()
              .take(8))
            (
              name: _text(g['name']),
              vram: _number(g['vram']),
              shared: g['shared'] == true
            )
        ],
        ram = _number(_map(j['ram'])['bytes']),
        modules = _number(_map(j['ram'])['modules']),
        eachModule = _number(_map(j['ram'])['each']),
        ramKind = _text(_map(j['ram'])['kind']),
        ramMhz = _number(_map(j['ram'])['mhz']),
        cl = _number(_map(j['ram'])['cl']),
        hasBattery = _map(j['power'])['battery'] is bool
            ? _map(j['power'])['battery'] as bool
            : null,
        batteryPercent = _percent(_map(j['power'])['percent']),
        charging = _map(j['power'])['charging'] == true;

  IconData get _powerIcon {
    if (hasBattery == false) return Icons.power_rounded;
    if (hasBattery == true && batteryPercent != null) {
      return charging
          ? Icons.battery_charging_full_rounded
          : Icons.battery_std_rounded;
    }
    return Icons.power_rounded;
  }

  String _powerLine(String unknown) {
    if (hasBattery == false) return translate('specs-power-plugged');
    if (hasBattery == true && batteryPercent != null) {
      final key = charging ? 'specs-power-charging' : 'specs-power-battery';
      return translate(key).replaceFirst('{}', '$batteryPercent');
    }
    return unknown;
  }

  String get _ghz => '${(cpuMhz / 1000).toStringAsFixed(2)} GHz';

  /// A card of 24 GB says a little less than that.
  static String size(int bytes) {
    final gb = bytes / (1 << 30);
    if (gb < 0.95) return '${(bytes / (1 << 20)).round()} MB';
    final whole = gb.round();
    return (gb - whole).abs() < 0.1 ? '$whole GB' : '${gb.toStringAsFixed(1)} GB';
  }

  /// What the window shows: a symbol, a title, and one or more lines. The first line counts most.
  /// A [phone] is too narrow for the speed of the processor and the memory of the card beside the rest.
  List<(IconData, String, List<String>)> rows({bool phone = false}) {
    final unknown = translate('specs-unknown');
    return [
      (
        Icons.devices_rounded,
        'Operating System',
        [
          os.isEmpty ? unknown : os,
          if (build.isNotEmpty) '${translate('Build')}: $build',
        ]
      ),
      (
        Icons.memory_rounded,
        'Processor',
        [
          cpu.isEmpty ? unknown : cpu,
          [
            if (cores > 0) '$cores ${translate('cores')}',
            if (threads > 0) '$threads ${translate('threads')}',
            if (!phone && cpuMhz > 0) _ghz,
          ].join(' · '),
          if (phone && cpuMhz > 0) _ghz,
        ]
      ),
      (
        Icons.videogame_asset_rounded,
        'Graphics Card',
        [
          if (gpus.isEmpty) unknown,
          for (final g in gpus)
            ...() {
              final memory = g.vram > 0
                  ? '${size(g.vram)} VRAM'
                  : (g.shared ? translate('specs-shared-memory') : '');
              return phone || memory.isEmpty
                  ? [g.name, memory]
                  : ['${g.name} · $memory'];
            }(),
        ]
      ),
      (
        Icons.view_module_rounded,
        'RAM',
        [
          [
            ram == 0 ? unknown : size(ram),
            if (ramKind.isNotEmpty) ramKind,
            if (modules > 0 && eachModule > 0)
              '($modules × ${size(eachModule)})',
          ].join(' '),
          if (ramMhz > 0)
            '$ramMhz MHz · ${cl > 0 ? 'CL$cl' : translate('specs-no-cl')}'
          else
            translate('specs-no-speed'),
        ]
      ),
      (
        _powerIcon,
        'Power Status',
        [_powerLine(unknown)]
      ),
      (
        Icons.verified_rounded,
        'Byte Connect',
        [version.isEmpty ? unknown : '${translate('Version')} $version']
      ),
    ];
  }
}

/// The answer of the device, or what to say when there is none.
Future<(DeviceSpecs?, String)> askSpecs(
    {String id = '', String node = '', bool me = false, LinkAskFn? ask}) async {
  Map<String, dynamic> reply = const {};
  try {
    reply = await (ask ?? linkModel.ask)({
      'op': 'specs',
      if (me) 'me': true,
      if (id.isNotEmpty) 'id': id,
      if (node.isNotEmpty) 'node': node,
    });
  } catch (_) {}
  if (reply['specs'] is Map) return (DeviceSpecs(reply['specs'] as Map), '');
  final error = reply['error'];
  return (null, error is String && error.isNotEmpty ? error : 'Failed');
}

void showDeviceSpecs(
    {String id = '', String node = '', required String name, bool me = false}) {
  final answer = askSpecs(id: id, node: node, me: me);
  gFFI.dialogManager.show((setState, close, context) => CustomAlertDialog(
        title: Text('${translate('Info')}: $name',
            maxLines: 2, overflow: TextOverflow.ellipsis),
        contentBoxConstraints: const BoxConstraints(minWidth: 360, maxWidth: 440),
        content: DeviceSpecsView(answer),
        actions: [dialogButton('Close', onPressed: close, isOutline: true)],
        onSubmit: close,
        onCancel: close,
      ));
}

class DeviceSpecsView extends StatelessWidget {
  final Future<(DeviceSpecs?, String)> answer;
  const DeviceSpecsView(this.answer, {super.key});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final phone = isMobile &&
        !isTv &&
        MediaQuery.of(context).size.shortestSide < 600;
    return FutureBuilder(
      future: answer,
      builder: (context, snapshot) {
        final data = snapshot.data;
        if (data == null) {
          return const SizedBox(
              height: 120,
              child: Center(
                  child: SizedBox(
                      width: 26,
                      height: 26,
                      child: CircularProgressIndicator(strokeWidth: 2.5))));
        }
        final (specs, error) = data;
        if (specs == null) {
          return Text(translate(error == 'offline' ? 'Offline' : error),
              style: TextStyle(fontSize: 14, height: 1.45, color: g.textDim));
        }
        return Column(mainAxisSize: MainAxisSize.min, children: [
          for (final (i, (icon, title, lines)) in specs.rows(phone: phone).indexed) ...[
            if (i > 0) Divider(height: 18, thickness: 1, color: g.hairline),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(icon, size: 20, color: g.accent)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(translate(title),
                          style: TextStyle(fontSize: 12.5, color: g.textDim)),
                      for (final (n, line) in lines.indexed)
                        if (line.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            // A number and its unit stay on one line.
                            child: Text(
                                line.replaceAllMapped(
                                    RegExp(r'(\d) (?=(GB|MB|GHz|MHz)\b)'),
                                    (m) => '${m[1]}\u00a0'),
                                style: TextStyle(
                                    fontSize: n == 0 ? 14 : 13,
                                    fontWeight: n == 0
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    color: g.text)),
                          ),
                    ]),
              ),
            ]),
          ],
        ]);
      },
    );
  }
}

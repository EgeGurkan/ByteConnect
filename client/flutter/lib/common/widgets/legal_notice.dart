import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../common.dart';
import 'glass.dart';
import 'device_card.dart';

const kByteConnectRepoUrl = 'https://github.com/EgeGurkan/ByteConnect';
const kByteConnectLicenseUrl =
    'https://github.com/EgeGurkan/ByteConnect/blob/main/LICENSE';
const kByteConnectNoticeUrl =
    'https://github.com/EgeGurkan/ByteConnect/blob/main/NOTICE.md';

Future<void> _openExternal(String url) async {
  if (await canLaunchUrlString(url)) {
    await launchUrlString(url, mode: LaunchMode.externalApplication);
  }
}

/// Subtle, small, muted clickable footer placed at the very bottom of Settings.
/// Links directly to the repository's AGPL-3.0 LICENSE, NOTICE.md, and source code.
class LegalFooterLink extends StatelessWidget {
  final EdgeInsetsGeometry padding;
  const LegalFooterLink({
    super.key,
    this.padding = const EdgeInsets.fromLTRB(12, 10, 12, 14),
  });

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final isTr = translate('Updates') == 'Güncellemeler';
    final style = TextStyle(
      fontSize: 11.5,
      height: 1.35,
      color: g.textDim.withOpacity(0.68),
    );
    final linkStyle = style.copyWith(
      decoration: TextDecoration.underline,
      decorationColor: g.textDim.withOpacity(0.42),
    );

    Widget link(String label, String url) => MouseRegion(
          cursor: SystemMouseCursors.click,
          child: KeyReach(
            radius: 4,
            onTap: () => _openExternal(url),
            child: GestureDetector(
              onTap: () => _openExternal(url),
              child: Text(label, style: linkStyle),
            ),
          ),
        );

    return Padding(
      padding: padding,
      child: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Byte Connect $version', style: style),
          const SizedBox(height: 3),
          // One line, also on a narrow phone.
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              link('AGPL-3.0', kByteConnectLicenseUrl),
              Text('  ·  ', style: style),
              link(isTr ? 'Açık Kaynak & Lisanslar' : 'Open Source & Notices',
                  kByteConnectNoticeUrl),
              Text('  ·  ', style: style),
              link(isTr ? 'Kaynak Kodu' : 'Source', kByteConnectRepoUrl),
            ]),
          ),
        ]),
      ),
    );
  }
}

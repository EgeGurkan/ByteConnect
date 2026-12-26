import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../common.dart';
import 'dialog.dart';
import 'glass.dart';

const kByteConnectRepoUrl = 'https://github.com/EgeGurkan/ByteConnect';
const kByteConnectLicenseUrl =
    'https://github.com/EgeGurkan/ByteConnect/blob/main/LICENSE';
const kByteConnectNoticeUrl =
    'https://github.com/EgeGurkan/ByteConnect/blob/main/NOTICE.md';

class _ComponentCredit {
  final String name;
  final String license;
  final String note;
  const _ComponentCredit(this.name, this.license, this.note);
}

const _credits = <_ComponentCredit>[
  _ComponentCredit('RustDesk (1.5.5+)', 'AGPL-3.0', '© Purslane Tech Pte. Ltd. (modified)'),
  _ComponentCredit('iroh (1.7)', 'MIT / Apache-2.0 / BSD-3', '© N0, INC. (modified)'),
  _ComponentCredit('EasyTier (2.7.2)', 'LGPL-3.0', 'Virtual LAN rooms (unmodified)'),
  _ComponentCredit('RustCrypto SPAKE2', 'MIT / Apache-2.0', '© Brian Warner & RustCrypto'),
  _ComponentCredit('Wintun (Windows)', 'Wintun Prebuilt License', '© WireGuard LLC'),
  _ComponentCredit('usbmmidd_v2 (Windows)', 'Amyuni License', '© Amyuni Technologies Inc.'),
  _ComponentCredit('FFmpeg, libvpx, libaom, Opus, libyuv, libjpeg-turbo', 'LGPL / BSD / MIT', 'Media codecs & color conversion'),
  _ComponentCredit('Flutter', 'BSD-3-Clause', '© The Flutter Authors'),
];

/// Displays the Appropriate Legal Notices required by AGPL-3.0 and third-party licenses.
void showLegalNoticeDialog(BuildContext rootContext) {
  gFFI.dialogManager.show((setState, close, context) {
    final g = Glass.of(context);
    final itemRadius = concentricRadius(outerRadius: 18, padding: 14);
    final isTr = translate('Updates') == 'Güncellemeler';

    final title = isTr ? 'Lisans ve Açık Kaynak' : 'License & Open Source';
    final disclaimer = isTr
        ? 'Byte Connect, RustDesk (© Purslane Tech Pte. Ltd.) kaynak kodu üzerine kurulu özgür bir yazılımdır ve GNU Affero Genel Kamu Lisansı v3.0 (AGPL-3.0) ile lisanslanmıştır. Purslane Tech Pte. Ltd. veya RustDesk projesi ile bağlantılı değildir, desteklenmez ya da onaylanmaz.'
        : 'Byte Connect is free software based on RustDesk (© Purslane Tech Pte. Ltd.), licensed under the GNU Affero General Public License v3.0 (AGPL-3.0). It is not affiliated with, sponsored by, or endorsed by Purslane Tech Pte. Ltd. or the RustDesk project.';
    final warranty = isTr
        ? 'Bu yazılım yasaların izin verdiği ölçüde HİÇBİR GARANTİ OLMAKSIZIN sunulur. Tüm kaynak kodu ve değişiklikler GitHub deposunda kamuya açıktır.'
        : 'This software is provided WITHOUT ANY WARRANTY to the extent permitted by law. Complete corresponding source code is publicly available on GitHub.';
    final sourceLabel = isTr ? 'Kaynak Kodu (GitHub)' : 'Source Code (GitHub)';
    final agplLabel = 'AGPL-3.0 (LICENSE)';
    final noticeLabel = 'NOTICE.md';
    final thirdPartyLabel =
        isTr ? 'Paket Lisansları (Flutter)' : 'Package Licenses (Flutter)';

    Future<void> openUrl(String url) async {
      if (await canLaunchUrlString(url)) {
        await launchUrlString(url, mode: LaunchMode.externalApplication);
      }
    }

    return CustomAlertDialog(
      title: Text(title),
      contentBoxConstraints: const BoxConstraints(minWidth: 340, maxWidth: 480),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Byte Connect v$version · Copyright © 2026 EgeGurkan',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: g.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                disclaimer,
                style: TextStyle(fontSize: 12.5, height: 1.4, color: g.text),
              ),
              const SizedBox(height: 6),
              Text(
                warranty,
                style: TextStyle(fontSize: 12, height: 1.38, color: g.textDim),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => openUrl(kByteConnectRepoUrl),
                    icon: const Icon(Icons.code_rounded, size: 15),
                    label: Text(sourceLabel),
                  ),
                  OutlinedButton(
                    onPressed: () => openUrl(kByteConnectLicenseUrl),
                    child: Text(agplLabel),
                  ),
                  OutlinedButton(
                    onPressed: () => openUrl(kByteConnectNoticeUrl),
                    child: Text(noticeLabel),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: g.tile.withOpacity(0.65),
                  borderRadius: BorderRadius.circular(itemRadius),
                  border: Border.all(color: g.border),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < _credits.length; i++) ...[
                      if (i > 0)
                        Divider(height: 10, thickness: 1, color: g.hairline),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _credits[i].name,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: g.text,
                                  ),
                                ),
                                Text(
                                  _credits[i].note,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: g.textDim,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _credits[i].license,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: g.accent,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () {
            close();
            showLicensePage(
              context: rootContext,
              applicationName: 'Byte Connect',
              applicationVersion: version,
              applicationLegalese:
                  'Copyright © 2026 EgeGurkan · AGPL-3.0\nBuilt on RustDesk (© Purslane Tech Pte. Ltd., AGPL-3.0). Not affiliated with RustDesk.',
            );
          },
          child: Text(thirdPartyLabel),
        ),
        dialogButton('Close', onPressed: close),
      ],
      onCancel: close,
    );
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart';

/// The devices that the user added.
class MyGroup extends StatelessWidget {
  final EdgeInsets? menuPadding;
  const MyGroup({Key? key, this.menuPadding}) : super(key: key);

  @override
  Widget build(BuildContext context) => Align(
      alignment: Alignment.topLeft,
      child: MyGroupPeerView(menuPadding: menuPadding));
}

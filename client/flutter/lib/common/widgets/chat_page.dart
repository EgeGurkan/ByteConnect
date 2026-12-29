import 'package:dash_chat_2/dash_chat_2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_hbb/models/message_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../mobile/pages/home_page.dart';
import '../../models/call_model.dart';
import '../../models/lan_model.dart';
import 'call_view.dart';
import 'chats.dart';
import 'emoji_panel.dart';
import 'glass.dart';

enum ChatPageType {
  mobileMain,
  desktopCM,
}

class ChatPage extends StatelessWidget implements PageShape {
  late final ChatModel chatModel;
  final ChatPageType? type;

  ChatPage({ChatModel? chatModel, this.type}) {
    this.chatModel = chatModel ?? gFFI.chatModel;
  }

  @override
  final title = translate('chats-title');

  @override
  final icon = Stack(clipBehavior: Clip.none, children: [
    Obx(() => unreadTopRightBuilder(
        RxInt(gFFI.chatModel.mobileUnreadSum.value +
            messageModel.unreadSum +
            lanModel.unreadSum))),
    Positioned(
        left: -14,
        top: 0,
        bottom: 0,
        child: Center(
            child: CallDot(() => callModel.everywhere,
                margin: EdgeInsets.zero))),
  ]);

  @override
  final appBarActions = <Widget>[];

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: chatModel,
      child: Consumer<ChatModel>(
        builder: (context, chatModel, child) {
          final readOnly = type == ChatPageType.mobileMain &&
                  (chatModel.currentKey.connId == ChatModel.clientModeID ||
                      gFFI.serverModel.clients.every((e) =>
                          e.id != chatModel.currentKey.connId ||
                          chatModel.currentUser == null)) ||
              type == ChatPageType.desktopCM &&
                  gFFI.serverModel.clients
                          .firstWhereOrNull(
                              (e) => e.id == chatModel.currentKey.connId)
                          ?.disconnected ==
                      true;
          if (type == ChatPageType.mobileMain &&
              readOnly &&
              chatModel.page != chatModel.currentKey) {
            return DeviceChats(sessions: chatModel);
          }
          final chat = Container(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: Stack(
                children: [
                  LayoutBuilder(builder: (context, constraints) {
                    final chat = DashChat(
                      onSend: chatModel.send,
                      currentUser: chatModel.me,
                      messages: chatModel
                              .messages[chatModel.currentKey]?.chatMessages ??
                          [],
                      readOnly: readOnly,
                      inputOptions: InputOptions(
                        leading: [
                          if (!readOnly)
                            IconButton(
                                tooltip: translate('Emoji'),
                                icon: const Icon(Icons.emoji_emotions_outlined),
                                color: MyTheme.accent,
                                onPressed: () => pickEmoji(
                                    context, chatModel.textController)),
                        ],
                        focusNode: chatModel.inputNode,
                        textController: chatModel.textController,
                        inputTextStyle: TextStyle(
                            fontSize: 14,
                            fontFamilyFallback: const [emojiFont],
                            color:
                                Theme.of(context).textTheme.titleLarge?.color),
                        inputDecoration: InputDecoration(
                          isDense: true,
                          hintText: translate('Write a message'),
                          filled: true,
                          fillColor: Theme.of(context).colorScheme.background,
                          contentPadding: EdgeInsets.all(10),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10.0),
                            borderSide: const BorderSide(
                              width: 1,
                              style: BorderStyle.solid,
                            ),
                          ),
                        ),
                        sendButtonBuilder: (send) => defaultSendButton(
                          padding:
                              EdgeInsets.symmetric(horizontal: 6, vertical: 0),
                          color: MyTheme.accent,
                          icon: Icons.send_rounded,
                        )(chatModel.isConnManager
                            ? () => chatModel.checkSend(send)
                            : send),
                      ),
                      messageOptions: MessageOptions(
                        showOtherUsersAvatar: false,
                        showOtherUsersName: false,
                        textColor: Colors.white,
                        maxWidth: constraints.maxWidth * 0.7,
                        messageTextBuilder: (message, _, __) {
                          final isOwnMessage = message.user.id.isBlank!;
                          return Column(
                            crossAxisAlignment: isOwnMessage
                                ? CrossAxisAlignment.end
                                : CrossAxisAlignment.start,
                            children: <Widget>[
                              Text.rich(withEmoji(message.text, const TextStyle(color: Colors.white))),
                              Text(
                                "${message.createdAt.hour}:${message.createdAt.minute.toString().padLeft(2, '0')}",
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 8,
                                ),
                              ).marginOnly(top: 3),
                            ],
                          );
                        },
                        messageDecorationBuilder:
                            (message, previousMessage, nextMessage) {
                          final isOwnMessage = message.user.id.isBlank!;
                          return defaultMessageDecoration(
                            color:
                                isOwnMessage ? MyTheme.accent : Colors.blueGrey,
                            borderTopLeft: 8,
                            borderTopRight: 8,
                            borderBottomRight: isOwnMessage ? 2 : 8,
                            borderBottomLeft: isOwnMessage ? 8 : 2,
                          );
                        },
                      ),
                    ).workaroundFreezeLinuxMint();
                    return SelectionArea(child: chat);
                  }),
                ],
              ).paddingOnly(bottom: 8));
          if (type != ChatPageType.mobileMain) return chat;
          final user = chatModel.currentUser;
          final known = messageModel.nameOf(chatModel.currentKey.peerId);
          final said = user?.firstName ?? '';
          return Column(children: [
            Row(children: [
              GlassIconButton(
                  size: 44,
                  iconSize: 22,
                  icon: Icons.arrow_back_rounded,
                  tooltip: translate('Back'),
                  onPressed: chatModel.leavePage),
              const SizedBox(width: 4),
              Expanded(
                  child: Text(
                      known != chatModel.currentKey.peerId || said.isEmpty
                          ? known
                          : said,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600))),
            ]).marginSymmetric(horizontal: 8),
            Expanded(child: chat),
          ]);
        },
      ),
    );
  }
}

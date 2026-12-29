import Foundation
import UIKit
import AccountContext
import AsyncDisplayKit
import ChatControllerInteraction
import ChatMessageItem
import ChatMessageItemCommon
import ChatMessageItemImpl
import Display
import SettingsUI
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TextFormat

final class FermionDeletedMessageItem: ListViewItem, ChatHistoryItemWithHeaders {
    let index: EngineMessage.Index
    let revision: FermionHistoryStore.Revision
    let showsTime: Bool
    let presentationData: ChatPresentationData
    let header: ChatMessageDateHeader

    var headers: [ListViewItemHeader] { [header] }
    var neighborDescriptor: AnyEquatable { AnyEquatable(ChatHistoryItemNeighbor.replyCount(dateHeaderId: header.id)) }

    init(index: EngineMessage.Index, revision: FermionHistoryStore.Revision, showsTime: Bool, presentationData: ChatPresentationData,
         context: AccountContext, controllerInteraction: ChatControllerInteraction) {
        self.index = index
        self.revision = revision
        self.showsTime = showsTime
        self.presentationData = presentationData
        self.header = ChatMessageDateHeader(timestamp: index.timestamp, separableThreadId: nil, scheduled: false, displayHeader: nil,
                                            presentationData: presentationData, controllerInteraction: controllerInteraction, context: context)
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool,
                                 neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        async {
            let node = FermionDeletedMessageItemNode()
            let (layout, apply) = node.asyncLayout()(self, params, neighbors)
            Queue.mainQueue().async {
                node.contentSize = layout.contentSize
                node.insets = layout.insets
                completion(node, { (nil, { _ in apply() }) })
            }
        }
    }

    func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode,
                    params: ListViewItemLayoutParams, neighbors: ListViewItemNeighbors, animation: ListViewItemUpdateAnimation,
                    completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        Queue.mainQueue().async {
            guard let node = node() as? FermionDeletedMessageItemNode else { return }
            let layout = node.asyncLayout()
            async {
                let (layout, apply) = layout(self, params, neighbors)
                Queue.mainQueue().async { completion(layout, { _ in apply() }) }
            }
        }
    }
}

private final class FermionDeletedMessageItemNode: ListViewItemNode {
    private let bubbleNode = ASDisplayNode()
    private let backgroundNode = ASImageNode()
    private let authorNode = TextNode()
    private let bodyNode = TextNode()
    private let timeNode = TextNode()
    private var header: ChatMessageDateHeader?

    init() {
        super.init(layerBacked: false, rotated: true)
        self.transform = CATransform3DMakeRotation(.pi, 0.0, 0.0, 1.0)
        self.canBeUsedAsScrollToItemAnchor = false
        self.isAccessibilityElement = true
        self.accessibilityTraits = .staticText
        self.bubbleNode.alpha = 0.64
        self.bubbleNode.isUserInteractionEnabled = false
        self.bubbleNode.addSubnode(self.backgroundNode)
        self.bubbleNode.addSubnode(self.authorNode)
        self.bubbleNode.addSubnode(self.bodyNode)
        self.bubbleNode.addSubnode(self.timeNode)
        self.addSubnode(self.bubbleNode)
    }

    override func headers() -> [ListViewItemHeader]? {
        self.header.map { [$0] }
    }

    func asyncLayout() -> (FermionDeletedMessageItem, ListViewItemLayoutParams, ListViewItemNeighbors) -> (ListViewItemNodeLayout, () -> Void) {
        let authorLayout = TextNode.asyncLayout(self.authorNode)
        let bodyLayout = TextNode.asyncLayout(self.bodyNode)
        let timeLayout = TextNode.asyncLayout(self.timeNode)

        return { [weak self] item, params, neighbors in
            let data = item.presentationData
            let theme = data.theme.theme
            let colors = theme.chat.message.incoming
            let wallpaper = data.theme.wallpaper
            let graphics = PresentationResourcesChat.principalGraphics(theme: theme, wallpaper: wallpaper, bubbleCorners: data.chatBubbleCorners)
            let background: UIImage
            if graphics.incomingBubbleGradientImage != nil {
                let radius = data.chatBubbleCorners.mainRadius
                let bubble = wallpaper.isEmpty ? colors.bubble.withoutWallpaper : colors.bubble.withWallpaper
                background = messageBubbleImage(maxCornerRadius: radius, minCornerRadius: radius, incoming: true,
                    fillColor: bubble.fill.first ?? theme.list.itemBlocksBackgroundColor, strokeColor: bubble.stroke,
                    neighbors: .none, theme: theme.chat, wallpaper: wallpaper, knockout: false, extendedEdges: true)
            } else {
                background = graphics.chatMessageBackgroundIncomingImage
            }
            let russian = data.strings.baseLanguageCode == "ru"
            let showAuthor = item.index.id.peerId.namespace != Namespaces.Peer.CloudUser
            let author = showAuthor ? item.revision.author : nil
            let timestamp = item.showsTime ? stringForMessageTimestamp(timestamp: item.index.timestamp, dateTimeFormat: data.dateTimeFormat) : nil
            let body = fermionHistoryText(item.revision, russian: russian)
            let content = NSMutableAttributedString(attributedString: stringWithAppliedEntities(item.revision.text,
                entities: item.revision.entities, strings: data.strings, dateTimeFormat: data.dateTimeFormat,
                baseColor: colors.primaryTextColor, linkColor: colors.linkTextColor, baseFont: data.messageFont,
                linkFont: data.messageFont, boldFont: data.messageBoldFont, italicFont: data.messageItalicFont,
                boldItalicFont: data.messageBoldItalicFont, fixedFont: data.messageFixedFont, blockQuoteFont: data.messageBlockQuoteFont, message: nil))
            let attachments = String(body.dropFirst(item.revision.text.count))
            content.append(NSAttributedString(string: attachments, font: data.messageFont, textColor: colors.secondaryTextColor))

            let bubbleX = params.leftInset + (showAuthor ? 41.0 : 7.0)
            let available = params.width - bubbleX - params.rightInset - 12.0
            let width = max(1.0, min(available, floor((params.width - params.leftInset - params.rightInset) * 0.82)) - 27.0)
            func arguments(_ text: NSAttributedString?, lines: Int) -> TextNodeLayoutArguments {
                TextNodeLayoutArguments(attributedString: text, backgroundColor: nil, maximumNumberOfLines: lines, truncationType: .end,
                                        constrainedSize: CGSize(width: width, height: .greatestFiniteMagnitude), alignment: .natural, cutout: nil, insets: .zero)
            }
            let (authorText, applyAuthor) = authorLayout(arguments(author.map { NSAttributedString(string: $0, font: Font.semibold(13.0), textColor: colors.accentTextColor) }, lines: 1))
            let (bodyText, applyBody) = bodyLayout(arguments(content, lines: 0))
            let (timeText, applyTime) = timeLayout(arguments(timestamp.map { NSAttributedString(string: $0, font: Font.regular(11.0), textColor: colors.secondaryTextColor) }, lines: 1))
            let lastLineWidth = bodyText.linesRects().last?.maxX ?? 0.0
            let inlineTimeWidth = lastLineWidth + 7.0 + timeText.size.width
            let inlineTime = timestamp != nil && lastLineWidth > 0.0 && inlineTimeWidth <= width
            let textWidth = max(authorText.size.width, bodyText.size.width, inlineTime ? inlineTimeWidth : timeText.size.width)
            let bodyY = 6.0 + (author == nil ? 0.0 : authorText.size.height + 2.0)
            let bodyEnd = bodyY + bodyText.size.height
            let timeY = inlineTime ? bodyEnd - timeText.size.height : bodyEnd + (timestamp == nil ? 0.0 : 2.0)
            let bubbleSize = CGSize(width: textWidth + 27.0, height: max(bodyEnd, timeY + timeText.size.height) + 6.0)
            let dateAtBottom = !chatItemsHaveCommonDateHeader(item.header.id, ChatHistoryItemNeighbors(neighbors).next)
            let top = 2.0 + (dateAtBottom ? ChatMessageItemLayoutConstants.default.timestampHeaderHeight : 0.0)
            let layout = ListViewItemNodeLayout(contentSize: CGSize(width: params.width, height: bubbleSize.height),
                                                insets: UIEdgeInsets(top: top, left: 0.0, bottom: 2.0, right: 0.0))

            return (layout, { [weak self] in
                guard let self else { return }
                self.header = item.header
                self.backgroundNode.image = background
                self.bubbleNode.frame = CGRect(origin: CGPoint(x: bubbleX, y: 0.0), size: bubbleSize)
                self.backgroundNode.frame = CGRect(origin: .zero, size: bubbleSize)
                _ = applyAuthor()
                _ = applyBody()
                _ = applyTime()
                self.authorNode.frame = CGRect(origin: CGPoint(x: 15.0, y: 6.0), size: authorText.size)
                self.bodyNode.frame = CGRect(origin: CGPoint(x: 15.0, y: bodyY), size: bodyText.size)
                self.timeNode.frame = CGRect(origin: CGPoint(x: 15.0 + textWidth - timeText.size.width, y: timeY), size: timeText.size)
                self.accessibilityLabel = [russian ? "Удалённое сообщение" : "Deleted message", author, body, timestamp].compactMap { $0 }.joined(separator: ", ")
            })
        }
    }
}

//
//  GroupViews.swift
//  clipboardManager
//
//  How a group (several items copied or merged together) looks: a mosaic of
//  member tiles on its card, and a grid of larger tiles in Quick Look. Tiles
//  only ever draw thumbnails, never full images.
//

import SwiftUI

/// Up to four tiles: one, side by side, one large plus two, or a 2×2 grid
/// whose last tile counts what doesn't fit.
struct GroupMosaic: View {
    let members: [ClipboardItem]
    let thumbnailResolver: (String) -> URL?
    var spacing: CGFloat = 6

    var body: some View {
        let shown = Array(members.prefix(4))
        let overflow = members.count - shown.count
        Group {
            switch shown.count {
            case 0:
                Image(systemName: "square.stack")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case 1:
                tile(shown[0])
            case 2:
                HStack(spacing: spacing) { tile(shown[0]); tile(shown[1]) }
            case 3:
                HStack(spacing: spacing) {
                    tile(shown[0])
                    VStack(spacing: spacing) { tile(shown[1]); tile(shown[2]) }
                }
            default:
                VStack(spacing: spacing) {
                    HStack(spacing: spacing) { tile(shown[0]); tile(shown[1]) }
                    HStack(spacing: spacing) { tile(shown[2]); tile(shown[3], overflow: overflow) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tile(_ member: ClipboardItem, overflow: Int = 0) -> some View {
        GroupMemberTile(member: member, thumbnailURL: member.thumbnailPath.flatMap(thumbnailResolver), overflow: overflow)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Every member as a larger tile, for Quick Look.
struct GroupGridBody: View {
    let members: [ClipboardItem]
    let thumbnailResolver: (String) -> URL?

    @Environment(\.marketingRender) private var marketingRender

    var body: some View {
        if marketingRender {
            // The offline renderer can't draw scroll views or lazy grids.
            HStack(alignment: .top, spacing: 12) { tiles }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12)], spacing: 12) { tiles }
                    .padding(16)
            }
        }
    }

    private var tiles: some View {
                ForEach(Array(members.enumerated()), id: \.element.id) { index, member in
                    VStack(alignment: .leading, spacing: 6) {
                        GroupMemberTile(member: member, thumbnailURL: member.thumbnailPath.flatMap(thumbnailResolver), large: true)
                            .frame(height: 130)
                        HStack(spacing: 5) {
                            Text("\(index + 1)")
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .foregroundStyle(.secondary)
                            TypeBadge(style: member.style, size: 16)
                            Text(member.isSensitive ? member.headerTitle : member.displayTitle.isEmpty ? member.kind.title : member.displayTitle)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: 220)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(member.accessibilityLabel)
                }
    }
}

struct GroupMemberTile: View {
    let member: ClipboardItem
    let thumbnailURL: URL?
    var overflow: Int = 0
    var large = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: large ? 10 : 8) }

    var body: some View {
        // The tile's size comes from the layout, never from its picture: an
        // aspect-filled thumbnail would otherwise push the card's edges out.
        Color.clear
            .overlay { content }
            .clipped()
            .background(.primary.opacity(0.06))
            .overlay {
                if overflow > 0 {
                    ZStack {
                        Color.black.opacity(0.5)
                        Text("+\(overflow)")
                            .font(.system(size: 18, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.08), lineWidth: 1))
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var content: some View {
        if member.isSensitive {
            symbolTile(member.style.tileSymbol, caption: member.preview, tint: .red)
        } else {
            switch member.kind {
            case .image:
                ThumbnailImage(url: thumbnailURL, placeholderSymbol: "photo", contentMode: .fill)
            case .file, .video:
                if let thumbnailURL {
                    // A document reads as a page with its name under it, like Finder.
                    VStack(spacing: large ? 6 : 4) {
                        ThumbnailImage(url: thumbnailURL, placeholderSymbol: member.kind.symbolName, contentMode: .fit)
                            .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                            .overlay {
                                if member.kind == .video {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 20, height: 20)
                                        .background(.black.opacity(0.45), in: .circle)
                                }
                            }
                        Text(member.fileName ?? member.preview)
                            .font(.system(size: large ? 11 : 9.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, large ? 10 : 6)
                    .padding(.top, large ? 10 : 6)
                    .padding(.bottom, large ? 8 : 5)
                } else {
                    VStack(spacing: 4) {
                        FileIconView(path: member.filePath, size: large ? 56 : 30)
                        Text(member.fileName ?? member.preview)
                            .font(.system(size: large ? 11 : 9.5, weight: .medium))
                            .lineLimit(large ? 2 : 1)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.center)
                    }
                    .padding(6)
                }
            case .url:
                if let thumbnailURL {
                    ThumbnailImage(url: thumbnailURL, placeholderSymbol: "link", contentMode: .fill)
                        .overlay(alignment: .bottom) { nameStrip(member.displayTitle) }
                } else {
                    symbolTile("link", caption: member.displayTitle, tint: .blue)
                }
            case .color:
                let parsed = ParsedColor.parse(member.preview)
                (parsed?.swiftUIColor ?? .gray)
                    .overlay(alignment: .bottomLeading) {
                        Text(member.preview.uppercased())
                            .font(.system(size: large ? 11 : 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(parsed?.isLight == true ? .black.opacity(0.75) : .white)
                            .padding(5)
                    }
            case .text:
                Text(member.preview)
                    .font(.system(size: large ? 11.5 : 10))
                    .lineSpacing(1)
                    .padding(large ? 8 : 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .mask {
                        LinearGradient(stops: [.init(color: .black, location: 0.75), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                    }
            case .group:
                symbolTile("square.stack", caption: member.displayTitle, tint: .indigo)
            }
        }
    }

    private func symbolTile(_ symbol: String, caption: String, tint: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: large ? 22 : 14, weight: .semibold))
                .foregroundStyle(tint)
            Text(caption)
                .font(.system(size: large ? 11 : 9.5, weight: .medium))
                .lineLimit(large ? 2 : 1)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
        }
        .padding(6)
    }

    private func nameStrip(_ name: String) -> some View {
        Text(name)
            .font(.system(size: large ? 10.5 : 9, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity)
            .background(.black.opacity(0.45))
    }
}

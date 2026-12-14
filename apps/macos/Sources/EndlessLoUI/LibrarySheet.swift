import SwiftUI

/// The library sheet: the tracks you kept, and one line for the storage they live in.
/// It has no panel of its own — the fluid field calms and deepens behind it
/// (`FluidFieldView.isVeiled`) and the content is set straight onto that.
struct LibrarySheet: View {
    @ObservedObject var viewModel: RadioViewModel
    let metrics: SurfaceMetrics
    let onClose: () -> Void

    @State private var draftBudgetMiB: Double = 1024
    @State private var isEditingBudget: Bool = false

    private static let maxBudgetMiB: Double = 8192

    var body: some View {
        let lang = viewModel.language

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                GlyphButton(
                    systemName: "xmark",
                    size: 12,
                    weight: .medium,
                    help: EndlessLoL10n.closeDrawerTooltip(lang),
                    action: onClose
                )
                .padding(.trailing, -6)
            }
            .padding(.top, metrics.margin - 12)

            kept(lang)

            storage(lang)
                .padding(.top, 8)
                .padding(.bottom, metrics.margin - 10)
        }
        .padding(.horizontal, metrics.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            draftBudgetMiB = viewModel.cacheBudgetMiB
        }
        .onChange(of: viewModel.cacheBudgetBytes) { _, _ in
            if !isEditingBudget {
                draftBudgetMiB = viewModel.cacheBudgetMiB
            }
        }
    }

    // MARK: - Kept tracks

    @ViewBuilder
    private func kept(_ lang: AppLanguage) -> some View {
        if viewModel.likedTracks.isEmpty {
            Text(EndlessLoL10n.favoritesEmptyTitle(lang))
                .font(Typeface.text(13))
                .foregroundStyle(Ink.muted)
                .padding(.top, 10)
                .allowsHitTesting(false)
            Spacer(minLength: 0)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(viewModel.likedTracks.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Hairline()
                        }
                        KeptRow(
                            item: item,
                            isCurrent: item.id == viewModel.trackId,
                            lang: lang,
                            onPlay: { viewModel.playTrackById(item.id) },
                            onRemove: { viewModel.toggleLikeById(item.id) }
                        )
                    }
                }
            }
        }
    }

    // MARK: - Storage

    /// One line, two readings: the point is the storage limit (drag it), the bright part is
    /// how much of that limit is in use.
    private func storage(_ lang: AppLanguage) -> some View {
        let usedMB = Double(viewModel.cacheUsedBytes) / (1024.0 * 1024.0)
        let minMB = viewModel.minCacheBudgetMiB

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                (
                    Text(Self.formatSize(usedMB)).foregroundStyle(Ink.strong)
                        + Text(verbatim: "  /  " + Self.formatSize(draftBudgetMiB)).foregroundStyle(Ink.muted)
                )
                .font(Typeface.figures(12))
                .lineLimit(1)
                .allowsHitTesting(false)

                Spacer(minLength: 10)

                TextButton(
                    title: EndlessLoL10n.clearCacheTitle(lang),
                    help: EndlessLoL10n.pruneCacheButtonTitle(lang),
                    action: { viewModel.pruneEphemeralCache() }
                )
            }

            LineSlider(
                value: Binding(
                    get: { log2(max(draftBudgetMiB, minMB)) },
                    set: { newLog2 in
                        let snapped = (pow(2.0, newLog2) / 16.0).rounded() * 16.0
                        draftBudgetMiB = min(max(snapped, minMB), Self.maxBudgetMiB)
                        viewModel.setCacheBudgetMiB(draftBudgetMiB)
                    }
                ),
                range: log2(minMB)...log2(Self.maxBudgetMiB),
                fill: usedMB / max(draftBudgetMiB, 1.0),
                onEditingChanged: { isEditingBudget = $0 }
            )
            .frame(height: 24)
            .padding(.horizontal, -LineSlider.inset)
            .help(EndlessLoL10n.cacheBudgetTitle(lang))
        }
    }

    /// "142.8 MB", "1 GB", "1.5 GB".
    static func formatSize(_ megabytes: Double) -> String {
        if megabytes >= 1024 {
            let gb = megabytes / 1024.0
            return gb.rounded() == gb
                ? String(format: "%.0f GB", gb)
                : String(format: "%.2f GB", gb)
        }
        return megabytes.rounded() == megabytes
            ? String(format: "%.0f MB", megabytes)
            : String(format: "%.1f MB", megabytes)
    }
}

// MARK: - Parts

/// Let listeners distinguish untitled favorites, including multiple takes
/// from the same station. Only the stable ID is used for playback and removal.
private struct KeptRow: View {
    let item: LikedTrackItem
    let isCurrent: Bool
    let lang: AppLanguage
    let onPlay: () -> Void
    let onRemove: () -> Void

    @State private var isHovering = false

    var body: some View {
        let station = EndlessLoL10n.stationName(id: item.station_id, lang: lang)

        return HStack(alignment: .center, spacing: 4) {
            Button(action: onPlay) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(station)
                        .font(Typeface.text(14))
                        .foregroundStyle(isCurrent || isHovering ? Ink.strong : Ink.body)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    if let created = item.created_at {
                        let date = Date(timeIntervalSince1970: TimeInterval(created))
                        Text(date.formatted(.dateTime
                            .month(.twoDigits).day(.twoDigits)
                            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
                            .locale(Locale(identifier: lang.rawValue + "@hours=h23"))))
                            .font(Typeface.figures(11))
                            .foregroundStyle(Ink.faint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Text(item.durationLabel)
                        .font(Typeface.figures(12))
                        .foregroundStyle(Ink.muted)
                        .fixedSize()
                }
                .padding(.vertical, 13)
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.14), value: isHovering)
            }
            .buttonStyle(PressStyle())
            .onHover { isHovering = $0 }
            .help(EndlessLoL10n.playFavoriteTooltip(lang))

            GlyphButton(
                systemName: "heart.fill",
                size: 12,
                isOn: true,
                help: EndlessLoL10n.removeFavoriteTooltip(lang),
                action: onRemove
            )
            .padding(.trailing, -7)
        }
    }
}

import SwiftUI

/// The station picker sheet: all 12 stations laid out cleanly in two columns straight
/// over the calmed, deepened fluid field (`FluidFieldView.isVeiled`), with zero scrolling.
/// Hovering any station previews its style subtitle and BPM in the quiet footer below.
struct StationsSheet: View {
    @ObservedObject var viewModel: RadioViewModel
    let metrics: SurfaceMetrics
    let onClose: () -> Void

    @State private var hoveredStationId: String?

    private var lang: AppLanguage { viewModel.language }

    private var previewStation: StationItem? {
        if let id = hoveredStationId,
           let match = viewModel.stations.first(where: { $0.id == id })
        {
            return match
        }
        if viewModel.stationIndex >= 0, viewModel.stationIndex < viewModel.stations.count {
            return viewModel.stations[viewModel.stationIndex]
        }
        return viewModel.stations.first
    }

    var body: some View {
        let stations = viewModel.stations
        let split = (stations.count + 1) / 2
        let leftStations = Array(stations.prefix(split))
        let rightStations = Array(stations.dropFirst(split))

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(EndlessLoL10n.stationsMenuTitle(lang))
                        .font(Typeface.text(17, .medium))
                        .foregroundStyle(Ink.strong)
                    Text(String(format: "%02d", stations.count))
                        .font(Typeface.figures(11.5, .regular))
                        .foregroundStyle(Ink.faint)
                }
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
            .padding(.top, metrics.margin - 9)

            Hairline()
                .padding(.top, 7)
                .padding(.bottom, 4)

            HStack(alignment: .top, spacing: 14) {
                column(leftStations)
                column(rightStations)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Hairline()
                .padding(.top, 4)

            footer
                .padding(.top, 8)
                .padding(.bottom, metrics.margin - 10)
        }
        .padding(.horizontal, metrics.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func column(_ items: [StationItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { station in
                StationGridRow(
                    station: station,
                    name: EndlessLoL10n.stationName(id: station.id, lang: lang),
                    shortcut: StationShortcut.label(for: station.index),
                    isSelected: station.index == viewModel.stationIndex,
                    onHoverChanged: { inside in
                        if inside {
                            hoveredStationId = station.id
                        } else if hoveredStationId == station.id {
                            hoveredStationId = nil
                        }
                    },
                    onSelect: {
                        viewModel.selectStation(station.index)
                        onClose()
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var footer: some View {
        if let preview = previewStation {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(EndlessLoL10n.stationSubtitle(id: preview.id, lang: lang))
                    .font(Typeface.text(11, .regular))
                    .foregroundStyle(Ink.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.80)
                Spacer(minLength: 4)
                if preview.bpm_range.count >= 2 {
                    Text("\(preview.bpm_range[0])–\(preview.bpm_range[1]) BPM")
                        .font(Typeface.figures(10.5, .regular))
                        .foregroundStyle(Ink.faint)
                        .fixedSize()
                }
            }
            .frame(height: 16)
            .allowsHitTesting(false)
        }
    }
}

private struct StationGridRow: View {
    let station: StationItem
    let name: String
    let shortcut: String?
    let isSelected: Bool
    let onHoverChanged: (Bool) -> Void
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 6) {
                if let shortcut {
                    Text(shortcut)
                        .font(Typeface.figures(10.5, isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? Ink.strong : (isHovering ? Ink.muted : Ink.faint))
                        .frame(width: 12, alignment: .center)
                }
                Text(name)
                    .font(Typeface.text(13, isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected || isHovering ? Ink.strong : Ink.body)
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
                if isSelected {
                    Circle()
                        .fill(Ink.strong)
                        .frame(width: 4, height: 4)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.14), value: isHovering)
        }
        .buttonStyle(PressStyle())
        .onHover { inside in
            isHovering = inside
            onHoverChanged(inside)
        }
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

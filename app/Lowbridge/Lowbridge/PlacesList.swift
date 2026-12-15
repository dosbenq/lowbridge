import SwiftUI

/// Home, Work, favourites, then recents: shown at the top of search while the field is focused and empty (LB-054).
/// Renders nothing when there are no saved places.
struct PlacesList: View {
    var onPick: (Place) -> Void
    private let store = PlacesStore.shared

    private struct Row: Identifiable {
        var icon: String, kind: String, place: Place
        var id: String { kind + place.id }
    }

    private var rows: [Row] {
        let p = store.places
        var r: [Row] = []
        if let h = p.home { r.append(Row(icon: "house.fill", kind: "Home", place: h)) }
        if let w = p.work { r.append(Row(icon: "briefcase.fill", kind: "Work", place: w)) }
        r += p.favourites.map { Row(icon: "star.fill", kind: "Favourite", place: $0) }
        r += p.otherRecents.map { Row(icon: "clock", kind: "Recent", place: $0) }
        return Array(r.prefix(8))  // the rest stay reachable by typing
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows) { row in
                HStack(spacing: 8) {
                    Button { onPick(row.place) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: row.icon).foregroundStyle(.secondary).frame(width: 22)
                            VStack(alignment: .leading) {
                                Text(row.place.name).foregroundStyle(.primary).lineLimit(1)
                                Text(row.kind).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    Menu { PlaceMenu(place: row.place) } label: { Image(systemName: "ellipsis.circle").foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
            if !rows.isEmpty { Divider() }
        }
    }
}

/// Set Home, Work or a favourite for one place. Used on a search result (long-press menu), on a saved-place row.
struct PlaceMenu: View {
    var place: Place
    private let store = PlacesStore.shared

    var body: some View {
        let p = store.places
        let isHome = p.home?.id == place.id, isWork = p.work?.id == place.id, isFav = p.isFavourite(place)
        Button { store.setHome(isHome ? nil : place) } label: {
            Label(isHome ? "Remove Home" : "Set as Home", systemImage: "house")
        }
        Button { store.setWork(isWork ? nil : place) } label: {
            Label(isWork ? "Remove Work" : "Set as Work", systemImage: "briefcase")
        }
        Button { store.toggleFavourite(place) } label: {
            Label(isFav ? "Remove Favourite" : "Add to Favourites", systemImage: isFav ? "star.slash" : "star")
        }
    }
}

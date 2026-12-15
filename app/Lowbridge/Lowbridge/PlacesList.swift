import LowbridgePlaces
import SwiftUI

/// Home, Work, favourites, then recents: shown at the top of search while the field is focused and empty (LB-054).
/// Renders nothing when there are no saved places.
struct PlacesList: View {
    var onPick: (Place) -> Void
    private let store = PlacesStore.shared

    private var rows: [Places.Entry] { store.places.displayEntries }  // max 8, no repeats; the rest stay reachable by typing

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

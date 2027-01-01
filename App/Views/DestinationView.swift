import SwiftUI

/// The detail side of the window. Every place is empty until its sources exist.
struct DestinationView: View {
  let destination: Destination

  var body: some View {
    ContentUnavailableView {
      Label {
        Text(destination.title)
      } icon: {
        Image(systemName: destination.symbol)
      }
    } description: {
      Text(destination.emptyMessage)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityIdentifier("destination.\(destination.rawValue)")
    .navigationTitle(Text(destination.title))
  }
}

import Perception
import SwiftUI

enum ProjectAction {
    case open, openInNewWindow, showInFiles, rename, removeFromRecents, delete
}

struct ProjectIcon: View {
    let kind: Project.Kind
    var size: CGFloat = 40

    var body: some View {
        WithPerceptionTracking {
            Image(systemName: "doc")
                .font(.system(size: size, weight: .ultraLight))
                .foregroundStyle(.secondary)
                .overlay {
                    Image(systemName: kind.symbol)
                        .font(.system(size: size * 0.34, weight: .semibold))
                        .foregroundStyle(kind == .code || kind == .swift ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .offset(y: size * 0.1)
                }
                .frame(width: size, height: size * 1.2)
                .accessibilityHidden(true)
        }
    }
}

/// Shared by the ellipsis button and the context menu.
struct ProjectMenuItems: View {
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    let project: Project
    let perform: (ProjectAction) -> Void

    var body: some View {
        WithPerceptionTracking {
            Button("Open", systemImage: "arrow.up.forward.app") { perform(.open) }
            if supportsMultipleWindows {
                Button("Open in New Window", systemImage: "macwindow.badge.plus") { perform(.openInNewWindow) }
            }
            Button("Show in Files", systemImage: "folder") { perform(.showInFiles) }
            Button("Rename", systemImage: "pencil") { perform(.rename) }
            Divider()
            if project.isRecent {
                Button("Remove from Recents", systemImage: "clock.badge.xmark") { perform(.removeFromRecents) }
            }
            Button("Delete Project", systemImage: "trash", role: .destructive) { perform(.delete) }
        }
    }
}

struct EllipsisMenu: View {
    let project: Project
    let perform: (ProjectAction) -> Void

    var body: some View {
        WithPerceptionTracking {
            Menu {
                ProjectMenuItems(project: project, perform: perform)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .foregroundStyle(.primary)
            .hoverEffect()
            .accessibilityLabel("More actions for \(project.name)")
        }
    }
}

struct ProjectRow: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let project: Project
    let perform: (ProjectAction) -> Void

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 16) {
                Button { perform(.open) } label: {
                    HStack(spacing: 16) {
                        ProjectIcon(kind: project.kind, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(project.name).font(.headline)
                            Text(subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                        Spacer(minLength: 8)
                        if sizeClass == .regular {
                            Text(date).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                EllipsisMenu(project: project, perform: perform)
            }
            .frame(minHeight: 52)
            .contextMenu { ProjectMenuItems(project: project, perform: perform) }
        }
    }

    private var date: String { project.date.formatted(date: .abbreviated, time: .omitted) }

    private var subtitle: String {
        sizeClass == .regular ? project.location : "\(project.location) · \(date)"
    }
}

struct ProjectTile: View {
    let project: Project
    let perform: (ProjectAction) -> Void

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 6) {
                Button { perform(.open) } label: {
                    VStack(spacing: 6) {
                        ProjectIcon(kind: project.kind, size: 56)
                        Text(project.name).font(.headline).lineLimit(1)
                        Text(project.location)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2, reservesSpace: true)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                EllipsisMenu(project: project, perform: perform)
            }
            .padding(8)
            .hoverEffect()
            .contextMenu { ProjectMenuItems(project: project, perform: perform) }
        }
    }
}

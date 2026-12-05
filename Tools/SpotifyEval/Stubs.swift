import Foundation

// Stand-ins for the app-target symbols the Spotify sources call (defined next to `@main`
// in Jarvis/App/JarvisApp.swift, which a standalone tool can't link against).
func owLog(_ msg: String) {}

enum JarvisNotification {
    static func post(title: String, body: String, isError: Bool = false, identifierPrefix: String = "jarvis") {}
}

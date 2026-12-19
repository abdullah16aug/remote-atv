import Foundation

enum RemoteDirection: Int {
    case unknown = 0
    case startLong = 1
    case endLong = 2
    case short = 3
}

enum RemoteKeyCode: Int, CaseIterable {
    case home = 3
    case back = 4
    case dpadUp = 19
    case dpadDown = 20
    case dpadLeft = 21
    case dpadRight = 22
    case dpadCenter = 23
    case volumeUp = 24
    case volumeDown = 25
    case power = 26
    case menu = 82
    case search = 84
    case mediaPlayPause = 85
    case mediaStop = 86
    case mediaNext = 87
    case mediaPrevious = 88
    case mediaRewind = 89
    case mediaFastForward = 90
    case mute = 91
    case volumeMute = 164
    case channelUp = 166
    case channelDown = 167
    case settings = 176
    case tvInput = 178
    case guide = 172
    case info = 165
}

import Foundation
// Sets or removes the crash setting the way an app does.
let key = "DialogType" as CFString, place = "com.apple.CrashReporter" as CFString
let value = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] as CFString : nil
CFPreferencesSetValue(key, value, place, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
print(CFPreferencesSynchronize(place, kCFPreferencesCurrentUser, kCFPreferencesAnyHost))

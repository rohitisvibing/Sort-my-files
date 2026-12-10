// Sends one command to a Sort instance launched with SORT_DEMO=1 (see scripts/screenshots.sh).
//   swift scripts/demo-command.swift notch:review
import Foundation
let command = CommandLine.arguments.dropFirst().first ?? "notch:idle"
DistributedNotificationCenter.default().postNotificationName(.init("app.sort.Sort.demo"), object: command,
                                                              userInfo: nil, deliverImmediately: true)

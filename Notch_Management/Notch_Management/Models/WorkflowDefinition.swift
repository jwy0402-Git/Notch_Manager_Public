import Foundation
import CoreGraphics

struct WorkflowDefinition: Codable {
    let id: String
    let name: String
    let steps: [WorkflowStepDefinition]
}

struct WorkflowStepDefinition: Codable {
    let type: String
    let bundleID: String?
    let seconds: Double?
    let event: String?
    let frame: WorkflowFrame?
}

struct WorkflowFrame: Codable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

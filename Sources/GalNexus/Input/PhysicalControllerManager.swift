import Foundation
import GameController

public struct EmulatorControlCallbacks {
    public let onKeyDown: (VirtualKeySpec) -> Void
    public let onKeyUp: (VirtualKeySpec) -> Void
    public let onBindingPress: (EmulatorKeyBinding) -> Void
    public let onBindingRelease: (EmulatorKeyBinding) -> Void

    public init(
        onKeyDown: @escaping (VirtualKeySpec) -> Void,
        onKeyUp: @escaping (VirtualKeySpec) -> Void,
        onBindingPress: @escaping (EmulatorKeyBinding) -> Void,
        onBindingRelease: @escaping (EmulatorKeyBinding) -> Void
    ) {
        self.onKeyDown = onKeyDown
        self.onKeyUp = onKeyUp
        self.onBindingPress = onBindingPress
        self.onBindingRelease = onBindingRelease
    }
}

@MainActor
public final class PhysicalControllerManager: ObservableObject {
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var connectedControllerName: String?

    private var activeController: GCController?
    private var profileProvider: (() -> EmulatorControlProfile)?
    private var callbacks: EmulatorControlCallbacks?
    private var activeDirections: Set<EmulatorDirection> = []
    private var dpadDirections: Set<EmulatorDirection> = []
    private var stickDirections: Set<EmulatorDirection> = []
    private var observers: [NSObjectProtocol] = []

    public init() {
        registerConnectionObservers()
        refreshConnectedControllers()
    }

    deinit {
        let center = NotificationCenter.default
        for token in observers {
            center.removeObserver(token)
        }
    }

    public func bindSession(
        profileProvider: @escaping () -> EmulatorControlProfile,
        callbacks: EmulatorControlCallbacks
    ) {
        self.profileProvider = profileProvider
        self.callbacks = callbacks
        activeDirections.removeAll()
        dpadDirections.removeAll()
        stickDirections.removeAll()
        attachHandlersIfNeeded()
    }

    public func unbindSession() {
        releaseAllDirections()
        detachHandlers()
        profileProvider = nil
        callbacks = nil
    }

    public func refreshConnectedControllers() {
        if let first = GCController.controllers().first {
            activeController = first
            isConnected = true
            connectedControllerName = first.vendorName ?? "蓝牙手柄"
            attachHandlersIfNeeded()
        } else {
            activeController = nil
            isConnected = false
            connectedControllerName = nil
        }
    }

    private func registerConnectionObservers() {
        let center = NotificationCenter.default
        let didConnect = center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshConnectedControllers()
            }
        }
        let didDisconnect = center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.releaseAllDirections()
                self?.refreshConnectedControllers()
            }
        }
        observers = [didConnect, didDisconnect]
    }

    private func detachHandlers() {
        guard let gp = activeController?.extendedGamepad else { return }
        gp.dpad.valueChangedHandler = nil
        gp.leftThumbstick.valueChangedHandler = nil
        gp.buttonA.pressedChangedHandler = nil
        gp.buttonB.pressedChangedHandler = nil
        gp.buttonX.pressedChangedHandler = nil
        gp.buttonY.pressedChangedHandler = nil
        gp.leftShoulder.pressedChangedHandler = nil
        gp.rightShoulder.pressedChangedHandler = nil
        gp.buttonMenu.pressedChangedHandler = nil
        gp.buttonOptions?.pressedChangedHandler = nil
        gp.leftTrigger.pressedChangedHandler = nil
        gp.rightTrigger.pressedChangedHandler = nil
    }

    private func attachHandlersIfNeeded() {
        guard callbacks != nil, let gp = activeController?.extendedGamepad else { return }
        gp.valueChangedHandler = nil

        gp.dpad.valueChangedHandler = { [weak self] _, xValue, yValue in
            Task { @MainActor in
                guard let self else { return }
                var next: Set<EmulatorDirection> = []
                if xValue < -0.35 { next.insert(.left) }
                if xValue > 0.35 { next.insert(.right) }
                if yValue > 0.35 { next.insert(.up) }
                if yValue < -0.35 { next.insert(.down) }
                self.dpadDirections = next
                self.syncCombinedDirections()
            }
        }

        gp.leftThumbstick.valueChangedHandler = { [weak self] _, xValue, yValue in
            Task { @MainActor in
                guard let self else { return }
                let dz = CGFloat(self.profileProvider?().joystickDeadzone ?? 0.22)
                // GCController Y axis is +up; AnalogStickMapper expects screen coords (+down)
                self.stickDirections = AnalogStickMapper.directions(dx: CGFloat(xValue), dy: CGFloat(-yValue), deadzone: dz)
                self.syncCombinedDirections()
            }
        }

        bindButton(gp.buttonA, control: .btnA)
        bindButton(gp.buttonB, control: .btnB)
        bindButton(gp.buttonX, control: .btnX)
        bindButton(gp.buttonY, control: .btnY)
        bindButton(gp.leftShoulder, control: .btnL)
        bindButton(gp.rightShoulder, control: .btnR)
        bindButton(gp.buttonMenu, control: .btnStart)
        if let options = gp.buttonOptions {
            bindButton(options, control: .btnSelect)
        }

        gp.leftTrigger.pressedChangedHandler = { [weak self] _, _, pressed in
            Task { @MainActor in
                guard let self, let cb = self.callbacks else { return }
                if pressed {
                    cb.onBindingPress(.actionQuickSave)
                } else {
                    cb.onBindingRelease(.actionQuickSave)
                }
            }
        }
        gp.rightTrigger.pressedChangedHandler = { [weak self] _, _, pressed in
            Task { @MainActor in
                guard let self, let cb = self.callbacks else { return }
                if pressed {
                    cb.onBindingPress(.actionFastForwardToggle)
                } else {
                    cb.onBindingRelease(.actionFastForwardToggle)
                }
            }
        }
    }

    private func bindButton(_ button: GCControllerButtonInput, control: GamepadControlID) {
        button.pressedChangedHandler = { [weak self] _, _, pressed in
            Task { @MainActor in
                guard let self, let cb = self.callbacks else { return }
                let binding = self.profileProvider?().binding(for: control) ?? .enter
                if pressed {
                    cb.onBindingPress(binding)
                } else {
                    cb.onBindingRelease(binding)
                }
            }
        }
    }

    private func syncCombinedDirections() {
        guard let cb = callbacks else { return }
        let combined = dpadDirections.union(stickDirections)
        let released = activeDirections.subtracting(combined)
        let pressed = combined.subtracting(activeDirections)
        for dir in released {
            cb.onKeyUp(dir.virtualKeySpec)
        }
        for dir in pressed {
            cb.onKeyDown(dir.virtualKeySpec)
        }
        activeDirections = combined
    }

    private func releaseAllDirections() {
        guard let cb = callbacks else {
            activeDirections.removeAll()
            dpadDirections.removeAll()
            stickDirections.removeAll()
            return
        }
        for dir in activeDirections {
            cb.onKeyUp(dir.virtualKeySpec)
        }
        activeDirections.removeAll()
        dpadDirections.removeAll()
        stickDirections.removeAll()
    }
}

import SettingsUI
import TelegramCore

extension ChatControllerImpl {
    func openFermionChatExport(peer: EnginePeer) {
        fermionPresentChatExport(context: self.context, peer: peer, from: self, canExport: { [weak self] in
            guard let self, self.chatLocation.peerId == peer.id else { return false }
            return !self.presentationInterfaceState.copyProtectionEnabled && !self.presentationInterfaceState.myCopyProtectionEnabled
        })
    }
}

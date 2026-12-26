import Foundation
import SakuraCordModels

extension DiscordRESTProvider {
    func handleGatewayDispatch(name: String, body: JSONValue) async {
        await handleGatewayDispatch(name: name, payload: .json(body))
    }

    func handleGatewayDispatch(name: String, payload: GatewayDispatchPayload) async {
        if await handleGatewayBootstrapEvent(name: name, payload: payload) { return }
        if await handleGatewayGuildEvent(name: name, payload: payload) { return }
        let body = payload.materializedJSONValue()
        if await handleGatewayThreadEvent(name: name, body: body) { return }
        if await handleGatewayChannelEvent(name: name, body: body) { return }
        if await handleGatewayInteractionEvent(name: name, body: body) { return }
        if await handleGatewayMessageEvent(name: name, body: body) { return }
        if await handleGatewayMemberEvent(name: name, body: body) { return }
        if await handleGatewayRelationshipEvent(name: name, body: body) { return }
        _ = await handleGatewayVoiceEvent(name: name, body: body)
    }
}

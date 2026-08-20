import { Push, Socket } from "phoenix"
import { Subject } from "rxjs"

import { GET_API_SERVER_URL, LOCAL_PEER_ID } from "@common/consts"

import { Message, UserInfo } from "../common/types"
import { gtagEvent, umamiEvent } from "../common/utils"
import { MediaClient, MediaJoinReply, RemoteOffer, TrackMapping } from "./media"

type ServerPeer = {
  muted?: boolean
  name: string
  peerId: string
}

type JoinReply = {
  iceServers: RTCIceServer[]
  participants: ServerPeer[]
  peerId: string
}

export class ChatService {
  private room: string
  private participants: UserInfo[] = []
  private messages: Message[] = []
  private socket: Socket
  private socketRefs: string[] = []
  private channel: any = null
  private media: MediaClient | null = null
  private subject: Subject<UserInfo[]>
  private messageSubject: Subject<Message[]>

  constructor(roomName: string, subject, messageSubject) {
    this.room = roomName
    this.subject = subject
    this.messageSubject = messageSubject
    this.socket = new Socket(GET_API_SERVER_URL())
    this.socket.connect()
    this.socketRefs.push(this.socket.onError(this.handleSocketFailure))
    this.socketRefs.push(this.socket.onClose(this.handleSocketFailure))
  }

  public join = async (nickName: string) => {
    try {
      this.channel = this.socket.channel(`room:${this.room}`, {
        displayName: nickName,
      })
      this.registerChannelHandlers()
      const joined = (await this.phoenixChannelPushResult(
        this.channel.join()
      )) as JoinReply

      this.addPeer({ name: nickName, peerId: LOCAL_PEER_ID, muted: false })
      joined.participants.forEach(this.addPeer)

      this.media = new MediaClient({
        onError: this.handleMediaError,
        onLocalStream: (stream) => this.attachStream(LOCAL_PEER_ID, stream),
        onRemoteStream: this.attachStream,
        onReady: (sessionId) =>
          this.phoenixChannelPushResult(
            this.channel.push("media:ready", { sessionId })
          ),
        onStatus: (_status) => undefined,
        renegotiate: (payload) =>
          this.phoenixChannelPushResult(
            this.channel.push("media:renegotiate", payload)
          ),
      })

      const request = await this.media.start(joined.iceServers)
      const reply = (await this.phoenixChannelPushResult(
        this.channel.push("media:join", request)
      )) as MediaJoinReply
      await this.media.completeJoin(reply)
    } catch (error) {
      this.media?.close()
      this.handleMediaError(asError(error))
      gtagEvent("Room", this.room, nickName, "NoAudioStream")
      umamiEvent("Room", {
        type: "Client",
        message: "NoAudioStream",
        user: nickName,
        room: this.room,
      })
    }
  }

  public sendTextMessage = (message: string) => {
    if (!this.channel) return
    this.channel.push("textEvent", { data: message })
    this.messages.push({
      peerId: LOCAL_PEER_ID,
      name: this.getSelf()?.name || "",
      text: message,
    })
    this.messageSubject.next([...this.messages])
  }

  public muteSelf = () => {
    const me = this.getSelf()
    if (!me || !this.media || !this.channel) return
    const muted = !me.muteState
    this.media.setMuted(muted)
    this.channel.push("media:mute-changed", { muted })
    this.updateParticipants(
      this.participants.map((participant) =>
        participant.peerId === LOCAL_PEER_ID
          ? { ...participant, muteState: muted }
          : participant
      )
    )
  }

  public leave = () => {
    const sessionId = this.media?.getSessionId()
    if (sessionId && this.channel) {
      this.channel.push("media:leave", { sessionId })
    }
    this.media?.close()
    this.channel?.leave()
    this.socketOff()
    this.socket.disconnect()
  }

  private registerChannelHandlers = () => {
    this.channel.onError(this.handleSocketFailure)
    this.channel.onClose(this.handleSocketFailure)

    this.channel.on("peerJoined", this.addPeer)
    this.channel.on("peerLeft", ({ peerId }) => this.removePeer(peerId))
    this.channel.on("peerMuted", ({ peerId, muted }) => {
      this.updateParticipants(
        this.participants.map((participant) =>
          participant.peerId === peerId
            ? { ...participant, muteState: Boolean(muted) }
            : participant
        )
      )
    })
    this.channel.on("mediaRemoteOffer", (offer: RemoteOffer) => {
      this.media?.acceptRemoteOffer(offer)
    })
    this.channel.on("mediaTrackMappings", ({ tracks = [] }) => {
      this.media?.registerTrackMappings(tracks as TrackMapping[])
    })
    this.channel.on("mediaError", ({ error }) => {
      this.handleMediaError(new Error(error || "Media signaling failed"))
    })
    this.channel.on("textEvent", (event: any) => {
      const data = event.data
      const userName = this.getNameByPeerId(data.peerId)
      if (userName === null) return
      this.messages.push({
        peerId: data.peerId,
        name: userName,
        text: data.text,
      })
      this.messageSubject.next([...this.messages])
    })
  }

  private updateParticipants = (users: UserInfo[]) => {
    this.participants = users
    this.subject.next([...users])
  }

  private getSelf = () =>
    this.participants.find(
      (participant) => participant.peerId === LOCAL_PEER_ID
    ) || null

  private getNameByPeerId = (peerId: string) =>
    this.participants.find((participant) => participant.peerId === peerId)
      ?.name || null

  private attachStream = (peerId: string, audioStream: MediaStream) => {
    this.updateParticipants(
      this.participants.map((participant) =>
        participant.peerId === peerId
          ? { ...participant, audioStream }
          : participant
      )
    )
  }

  private addPeer = (peer: ServerPeer) => {
    if (
      this.participants.some(
        (participant) => participant.peerId === peer.peerId
      )
    ) {
      return
    }
    this.updateParticipants([
      ...this.participants,
      {
        name: peer.name,
        peerId: peer.peerId,
        room: this.room,
        muteState: Boolean(peer.muted),
      },
    ])
  }

  private removePeer = (peerId: string) => {
    this.updateParticipants(
      this.participants.filter((participant) => participant.peerId !== peerId)
    )
  }

  private handleSocketFailure = () => {
    this.media?.close()
    this.socketOff()
    this.subject.error("Connection closed, please refresh the page")
    gtagEvent("Room", this.room, "Socket", "OnError")
    umamiEvent("Room", { type: "Socket", message: "OnError" })
  }

  private handleMediaError = (error: Error) => {
    console.error("Media error", error)
    this.subject.error(error.message || "Cannot connect audio")
  }

  private socketOff = () => {
    this.socket.off(this.socketRefs)
    this.socketRefs = []
  }

  private phoenixChannelPushResult = async (push: Push): Promise<any> =>
    new Promise((resolve, reject) => {
      push
        .receive("ok", (response: any) => resolve(response))
        .receive("error", (response: any) => reject(response))
        .receive("timeout", () =>
          reject(new Error("Signaling request timed out"))
        )
    })
}

function asError(error: unknown) {
  if (error instanceof Error) return error
  if (typeof error === "object" && error && "error" in error) {
    return new Error(String((error as { error: unknown }).error))
  }
  if (typeof error === "object" && error && "reason" in error) {
    return new Error(String((error as { reason: unknown }).reason))
  }
  return new Error(String(error))
}

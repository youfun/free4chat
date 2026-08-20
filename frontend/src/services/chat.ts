import { Socket, Push } from "phoenix"
import { Subject } from "rxjs"

import {
  LOCAL_PEER_ID,
  AUDIO_TRACK_CONSTRAINTS,
  GET_API_SERVER_URL,
} from "@common/consts"

import { UserInfo, Message } from "../common/types"
import { gtagEvent, umamiEvent } from "../common/utils"

const ICE_SERVERS = [{ urls: "stun:stun.l.google.com:19302" }]

type RemotePeer = {
  peerId: string
  name: string
  muted: boolean
}

export class ChatService {
  private room: string
  private participants: UserInfo[] = []
  private messages: Message[] = []

  private localAudioStream: MediaStream | null = null
  private localTracksAdded = false

  private socket: Socket
  private webrtcSocketRefs: string[] = []
  private webrtcChannel

  private pc: RTCPeerConnection | null = null
  private streamToPeer = new Map<string, string>()
  private pendingStreams = new Map<string, MediaStream>()
  private offerQueue: Promise<void> = Promise.resolve()

  private subject: Subject<UserInfo[]>
  private messageSubject: Subject<Message[]>

  constructor(roomName: string, subject, messageSubject) {
    this.room = roomName
    this.subject = subject
    this.messageSubject = messageSubject
    this.socket = new Socket(GET_API_SERVER_URL())
    this.socket.connect()
    if (!this.socket.isConnected) {
      this.subject.error("cannot connect server!")
      gtagEvent("Room", roomName, "Server", "NotConnect")
      umamiEvent("Room", { type: "Server", message: "NotConnect" })
      return
    }

    this.webrtcSocketRefs.push(this.socket.onError(this.leave))
    this.webrtcSocketRefs.push(this.socket.onClose(this.leave))
  }

  private bindChannel = () => {
    this.webrtcChannel.onError(() => {
      this.socketOff()
      this.subject.error("on error, please refresh the page!")
      gtagEvent("Room", this.room, "Socket", "OnError")
      umamiEvent("Room", { type: "Socket", message: "OnError" })
    })

    this.webrtcChannel.onClose(() => {
      this.socketOff()
      this.subject.error("on close, please refresh the page!")
      gtagEvent("Room", this.room, "Socket", "OnClose")
      umamiEvent("Room", { type: "Socket", message: "OnClose" })
    })

    this.webrtcChannel.on("sdp_offer", (payload: any) => {
      this.offerQueue = this.offerQueue
        .then(() => this.handleOffer(payload))
        .catch((error) => {
          console.error("Failed to apply SDP offer", error)
          this.subject.error("WebRTC negotiation failed, refresh and try again")
        })
    })

    this.webrtcChannel.on("ice_candidate", (payload: any) => {
      if (!this.pc || !payload?.body) return
      try {
        this.pc.addIceCandidate(JSON.parse(payload.body))
      } catch (error) {
        console.error("Failed to add ICE candidate", error)
      }
    })

    this.webrtcChannel.on("peer_joined", (peer: RemotePeer) => {
      this.addPeer({
        id: peer.peerId,
        metadata: { displayName: peer.name, active: !peer.muted },
      })
    })

    this.webrtcChannel.on("peer_left", (peer: RemotePeer) => {
      this.removePeer({ id: peer.peerId })
    })

    this.webrtcChannel.on("peer_muted", (payload: { peerId: string; muted: boolean }) => {
      this.updateTrackStatus(payload.peerId, !payload.muted)
    })

    this.webrtcChannel.on("textEvent", (event: any) => {
      const data = event.data
      const userName = this.getNameByPeerId(data.peerId)
      if (userName !== null) {
        this.messages.push({
          peerId: data.peerId,
          name: userName,
          text: data.text,
        })
        this.messageSubject.next([...this.messages])
      }
    })
  }

  public join = async (nickName: string) => {
    await this.askForPermissions()
    try {
      this.localAudioStream = await navigator.mediaDevices.getUserMedia({
        audio: AUDIO_TRACK_CONSTRAINTS,
      })
    } catch (error) {
      console.error("Error while getting local audio stream", error)
      gtagEvent("Room", this.room, nickName, "NoAudioStream")
      umamiEvent("Room", {
        type: "Client",
        message: "NoAudioStream",
        user: nickName,
        room: this.room,
      })
    }

    this.addPeer({
      id: LOCAL_PEER_ID,
      metadata: { displayName: nickName, active: true },
    })
    this.attachStream(LOCAL_PEER_ID, this.localAudioStream)

    this.pc = this.createPeerConnection()
    this.webrtcChannel = this.socket.channel(`room:` + this.room, {
      displayName: nickName,
    })
    this.bindChannel()

    const reply = await this.phoenixChannelPushResult(this.webrtcChannel.join())
    ;(reply?.peers || []).forEach((peer: RemotePeer) => {
      this.addPeer({
        id: peer.peerId,
        metadata: { displayName: peer.name, active: !peer.muted },
      })
    })
  }

  private createPeerConnection = () => {
    const pc = new RTCPeerConnection({ iceServers: ICE_SERVERS })

    pc.onicecandidate = (event) => {
      if (!event.candidate) return
      this.webrtcChannel.push("ice_candidate", {
        body: JSON.stringify(event.candidate),
      })
    }

    pc.onconnectionstatechange = () => {
      if (pc.connectionState === "failed") {
        this.subject.error("WebRTC connection failed, refresh and try again")
      }
    }

    pc.ontrack = (event) => {
      const stream = event.streams[0]
      if (!stream) return
      const peerId = this.streamToPeer.get(stream.id)
      if (!peerId) {
        console.warn("Unknown remote stream", stream.id)
        return
      }
      this.attachStream(peerId, stream)
    }

    return pc
  }

  private handleOffer = async (payload: { body: string; streams?: { peerId: string; streamId: string }[] }) => {
    if (!this.pc) return

    ;(payload.streams || []).forEach((stream) => {
      this.streamToPeer.set(stream.streamId, stream.peerId)
    })

    await this.pc.setRemoteDescription({ type: "offer", sdp: payload.body })

    if (!this.localTracksAdded && this.localAudioStream) {
      this.localAudioStream.getTracks().forEach((track) => {
        this.pc!.addTrack(track, this.localAudioStream!)
      })
      this.localTracksAdded = true
    }

    const answer = await this.pc.createAnswer()
    await this.pc.setLocalDescription(answer)
    this.webrtcChannel.push("sdp_answer", { body: answer.sdp })
  }

  private updateParticipants = (users: UserInfo[]) => {
    const me = this.getSelf()
    this.participants = users
    if (me) {
      this.participants
        .filter((p) => p.peerId === LOCAL_PEER_ID)
        .map((p) => {
          p.audioStream = me.audioStream
          p.muteState = me.muteState || false
          p.room = me.room
        })
    }
    this.subject.next(this.participants)
  }

  public sendTextMessage = (message: string) => {
    this.webrtcChannel.push("textEvent", { data: message })
    this.messages.push({
      peerId: LOCAL_PEER_ID,
      name: this.getSelf().name,
      text: message,
    })
    this.messageSubject.next([...this.messages])
  }

  public muteSelf = () => {
    const me = this.getSelf()
    if (me === null) return
    this.localAudioStream
      ?.getAudioTracks()
      .forEach((track) => (track.enabled = !track.enabled))
    const muted = !me.muteState
    this.webrtcChannel.push("mute", { muted })
    this.updateParticipants(
      this.participants.map((p) => {
        if (p.peerId === LOCAL_PEER_ID) {
          p.muteState = muted
        }
        return p
      })
    )
  }

  private getSelf = () => {
    const findMe = this.participants.filter((p) => p.peerId === LOCAL_PEER_ID)
    return findMe.length > 0 ? findMe[0] : null
  }

  private getNameByPeerId = (peerId: string) => {
    const findMe = this.participants.filter((p) => p.peerId === peerId)
    return findMe.length > 0 ? findMe[0].name : null
  }

  private attachStream = (peerId: string, audio: MediaStream) => {
    const exists = this.participants.some((p) => p.peerId === peerId)
    if (!exists) {
      this.pendingStreams.set(peerId, audio)
      return
    }

    this.pendingStreams.delete(peerId)
    this.updateParticipants(
      this.participants.map((p) => {
        if (p.peerId === peerId) {
          p.audioStream = audio
        }
        return p
      })
    )
  }

  private updateTrackStatus = (peerId: string, status: boolean) => {
    this.updateParticipants(
      this.participants.map((p) => {
        if (p.peerId === peerId) {
          p.muteState = !status
        }
        return p
      })
    )
  }

  private socketOff = () => {
    this.socket.off(this.webrtcSocketRefs)
    while (this.webrtcSocketRefs.length > 0) {
      this.webrtcSocketRefs.pop()
    }
  }

  private leave = () => {
    this.pc?.close()
    this.pc = null
    this.webrtcChannel?.leave()
    this.socketOff()
  }

  private addPeer = (peer: { id: string; metadata: { displayName: string; active?: boolean } }) => {
    const users = this.participants
    const findPeers = users.filter((u) => u.peerId === peer.id)
    if (findPeers.length === 0) {
      users.push({
        name: peer.metadata.displayName,
        peerId: peer.id,
        room: this.room,
        muteState: peer.metadata.active === false,
        audioStream: this.pendingStreams.get(peer.id) || null,
      })
      this.pendingStreams.delete(peer.id)
    }
    this.updateParticipants(users)
  }

  private removePeer = (peer: { id: string }) => {
    this.updateParticipants(
      this.participants.filter((u) => u.peerId !== peer.id)
    )
  }

  private askForPermissions = async (): Promise<void> => {
    let tmpVideoStream = await navigator.mediaDevices.getUserMedia({
      audio: true,
    })

    tmpVideoStream.getTracks().forEach((track) => track.stop())
  }

  private phoenixChannelPushResult = async (push: Push): Promise<any> => {
    return new Promise((resolve, reject) => {
      push
        .receive("ok", (response: any) => resolve(response))
        .receive("error", (response: any) => reject(response))
    })
  }
}

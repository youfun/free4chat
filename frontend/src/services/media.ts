export type SessionDescription = {
  type: RTCSdpType
  sdp: string
}

export type TrackMapping = {
  mid: string
  peerId?: string
  trackName: string
}

export type MediaJoinRequest = {
  sessionDescription: SessionDescription
  tracks: Array<{
    kind: string
    location: "local"
    mid: string
    trackName: string
  }>
}

export type MediaJoinReply = {
  sessionId: string
  sessionDescription: SessionDescription
  tracks?: TrackMapping[]
}

export type RemoteOffer = {
  negotiationId: string
  sessionDescription: SessionDescription
  tracks?: TrackMapping[]
}

type MediaCallbacks = {
  onError: (error: Error) => void
  onLocalStream: (stream: MediaStream) => void
  onRemoteStream: (peerId: string, stream: MediaStream) => void
  onStatus: (status: RTCPeerConnectionState | "requesting-permission") => void
  renegotiate: (payload: {
    negotiationId: string
    sessionId: string
    sessionDescription: SessionDescription
  }) => Promise<void>
}

const DEFAULT_ICE_SERVERS: RTCIceServer[] = [
  { urls: "stun:stun.cloudflare.com:3478" },
]

export class MediaClient {
  private callbacks: MediaCallbacks
  private joinComplete = false
  private localStream: MediaStream | null = null
  private negotiation: Promise<void> = Promise.resolve()
  private peerConnection: RTCPeerConnection | null = null
  private pendingRemoteTracks = new Map<string, RTCTrackEvent>()
  private queuedRemoteOffers: RemoteOffer[] = []
  private remoteStreams = new Map<string, MediaStream>()
  private sessionId: string | null = null
  private trackMappings = new Map<string, TrackMapping>()

  constructor(callbacks: MediaCallbacks) {
    this.callbacks = callbacks
  }

  public start = async (
    iceServers: RTCIceServer[] = DEFAULT_ICE_SERVERS
  ): Promise<MediaJoinRequest> => {
    if (this.peerConnection) throw new Error("Media is already started")

    this.callbacks.onStatus("requesting-permission")
    const stream = await navigator.mediaDevices.getUserMedia({
      audio: {
        autoGainControl: true,
        echoCancellation: true,
        noiseSuppression: true,
      },
      video: false,
    })

    this.localStream = stream
    const peerConnection = new RTCPeerConnection({
      iceServers: iceServers.length > 0 ? iceServers : DEFAULT_ICE_SERVERS,
    })
    this.peerConnection = peerConnection
    this.callbacks.onLocalStream(stream)

    peerConnection.addEventListener("connectionstatechange", () => {
      this.callbacks.onStatus(peerConnection.connectionState)
      if (peerConnection.connectionState === "failed") {
        this.callbacks.onError(new Error("WebRTC connection failed"))
      }
    })
    peerConnection.addEventListener("track", this.attachRemoteTrack)

    const publishers = stream.getAudioTracks().map((track) => ({
      track,
      transceiver: peerConnection.addTransceiver(track, {
        direction: "sendonly",
        streams: [stream],
      }),
    }))

    const offer = await peerConnection.createOffer()
    await peerConnection.setLocalDescription(offer)
    await waitForIceGathering(peerConnection)

    return {
      sessionDescription: serializeDescription(peerConnection.localDescription),
      tracks: publishers.map(({ track, transceiver }, index) => {
        if (transceiver.mid === null) {
          throw new Error("The browser did not assign a media section ID")
        }

        return {
          kind: track.kind,
          location: "local" as const,
          mid: transceiver.mid,
          trackName: index === 0 ? "microphone" : `microphone-${index + 1}`,
        }
      }),
    }
  }

  public completeJoin = async (reply: MediaJoinReply) => {
    if (!this.peerConnection) throw new Error("Media has not started")
    this.sessionId = reply.sessionId
    this.registerTrackMappings(reply.tracks || [])
    await this.peerConnection.setRemoteDescription(reply.sessionDescription)
    this.joinComplete = true

    const offers = this.queuedRemoteOffers
    this.queuedRemoteOffers = []
    offers.forEach(this.acceptRemoteOffer)
  }

  public acceptRemoteOffer = (offer: RemoteOffer) => {
    if (!this.joinComplete) {
      this.queuedRemoteOffers.push(offer)
      return
    }

    this.negotiation = this.negotiation
      .then(() => this.applyRemoteOffer(offer))
      .catch((error) => this.callbacks.onError(asError(error)))
  }

  public registerTrackMappings = (mappings: TrackMapping[]) => {
    mappings.forEach((mapping) => {
      if (!mapping.mid) return
      this.trackMappings.set(mapping.mid, mapping)
      const pending = this.pendingRemoteTracks.get(mapping.mid)
      if (pending) {
        this.pendingRemoteTracks.delete(mapping.mid)
        this.attachMappedRemoteTrack(mapping, pending)
      }
    })
  }

  public setMuted = (muted: boolean) => {
    this.localStream?.getAudioTracks().forEach((track) => {
      track.enabled = !muted
    })
  }

  public close = () => {
    this.localStream?.getTracks().forEach((track) => track.stop())
    this.peerConnection?.removeEventListener("track", this.attachRemoteTrack)
    this.peerConnection?.close()
    this.localStream = null
    this.joinComplete = false
    this.negotiation = Promise.resolve()
    this.peerConnection = null
    this.pendingRemoteTracks.clear()
    this.queuedRemoteOffers = []
    this.remoteStreams.clear()
    this.sessionId = null
    this.trackMappings.clear()
  }

  public getSessionId = () => this.sessionId

  private applyRemoteOffer = async (offer: RemoteOffer) => {
    if (!this.peerConnection || !this.sessionId) {
      throw new Error("Media session is not ready for renegotiation")
    }

    this.registerTrackMappings(offer.tracks || [])
    await this.peerConnection.setRemoteDescription(offer.sessionDescription)
    const answer = await this.peerConnection.createAnswer()
    await this.peerConnection.setLocalDescription(answer)
    await waitForIceGathering(this.peerConnection)

    await this.callbacks.renegotiate({
      negotiationId: offer.negotiationId,
      sessionId: this.sessionId,
      sessionDescription: serializeDescription(
        this.peerConnection.localDescription
      ),
    })
  }

  private attachRemoteTrack = (event: RTCTrackEvent) => {
    const mid = event.transceiver.mid
    if (!mid) return
    const mapping = this.trackMappings.get(mid)
    if (!mapping?.peerId) {
      this.pendingRemoteTracks.set(mid, event)
      return
    }

    this.attachMappedRemoteTrack(mapping, event)
  }

  private attachMappedRemoteTrack = (
    mapping: TrackMapping,
    event: RTCTrackEvent
  ) => {
    if (!mapping.peerId) return
    const stream = event.streams[0] || new MediaStream([event.track])
    this.remoteStreams.set(mapping.peerId, stream)
    this.callbacks.onRemoteStream(mapping.peerId, stream)
    event.track.addEventListener("ended", () => {
      this.remoteStreams.delete(mapping.peerId!)
    })
  }
}

function waitForIceGathering(peerConnection: RTCPeerConnection) {
  if (peerConnection.iceGatheringState === "complete") return Promise.resolve()

  return new Promise<void>((resolve, reject) => {
    const timeout = window.setTimeout(() => {
      cleanup()
      reject(new Error("ICE gathering timed out"))
    }, 15_000)

    const handleChange = () => {
      if (peerConnection.iceGatheringState === "complete") {
        cleanup()
        resolve()
      }
    }

    const cleanup = () => {
      window.clearTimeout(timeout)
      peerConnection.removeEventListener(
        "icegatheringstatechange",
        handleChange
      )
    }

    peerConnection.addEventListener("icegatheringstatechange", handleChange)
  })
}

function serializeDescription(
  description: RTCSessionDescription | null
): SessionDescription {
  if (!description?.sdp) throw new Error("Missing WebRTC session description")
  return { type: description.type, sdp: description.sdp }
}

function asError(error: unknown) {
  return error instanceof Error ? error : new Error(String(error))
}

import { MediaClient } from "../src/services/media"

describe("MediaClient", () => {
  const audioTrack = {
    addEventListener: jest.fn(),
    enabled: true,
    kind: "audio",
    stop: jest.fn(),
  } as unknown as MediaStreamTrack

  const localStream = {
    getAudioTracks: () => [audioTrack],
    getTracks: () => [audioTrack],
  } as unknown as MediaStream

  class FakePeerConnection {
    connectionState: RTCPeerConnectionState = "connected"
    iceConnectionState: RTCIceConnectionState = "connected"
    iceGatheringState: RTCIceGatheringState = "complete"
    localDescription: RTCSessionDescription | null = null
    remoteDescription: RTCSessionDescription | null = null

    addEventListener = jest.fn()
    removeEventListener = jest.fn()
    close = jest.fn()

    addTransceiver = jest.fn(() => ({ mid: "0" }))
    createOffer = jest.fn(async () => ({ type: "offer", sdp: "local-offer" }))
    createAnswer = jest.fn(async () => ({
      type: "answer",
      sdp: "local-answer",
    }))

    setLocalDescription = jest.fn(async (description) => {
      this.localDescription = description as RTCSessionDescription
    })

    setRemoteDescription = jest.fn(async (description) => {
      this.remoteDescription = description as RTCSessionDescription
    })
  }

  beforeEach(() => {
    jest.clearAllMocks()
    audioTrack.enabled = true

    Object.defineProperty(navigator, "mediaDevices", {
      configurable: true,
      value: { getUserMedia: jest.fn(async () => localStream) },
    })

    Object.defineProperty(window, "RTCPeerConnection", {
      configurable: true,
      value: FakePeerConnection,
    })
  })

  test("publishes one microphone and serializes a remote renegotiation", async () => {
    const renegotiate = jest.fn(async () => undefined)
    const onLocalStream = jest.fn()

    const onReady = jest.fn(async () => undefined)
    const media = new MediaClient({
      onError: jest.fn(),
      onLocalStream,
      onRemoteStream: jest.fn(),
      onReady,
      onStatus: jest.fn(),
      renegotiate,
    })

    const request = await media.start([
      {
        urls: "turns:turn.cloudflare.com:443",
        username: "user",
        credential: "credential",
      },
    ])

    expect(onLocalStream).toHaveBeenCalledWith(localStream)
    expect(request.sessionDescription).toEqual({
      type: "offer",
      sdp: "local-offer",
    })
    expect(request.tracks).toEqual([
      {
        kind: "audio",
        location: "local",
        mid: "0",
        trackName: "microphone",
      },
    ])

    await media.completeJoin({
      sessionId: "session-1",
      sessionDescription: { type: "answer", sdp: "server-answer" },
    })
    expect(onReady).toHaveBeenCalledWith("session-1")

    media.acceptRemoteOffer({
      negotiationId: "negotiation-1",
      sessionDescription: { type: "offer", sdp: "server-offer" },
    })
    await new Promise((resolve) => window.setTimeout(resolve, 0))

    expect(renegotiate).toHaveBeenCalledWith({
      negotiationId: "negotiation-1",
      sessionId: "session-1",
      sessionDescription: { type: "answer", sdp: "local-answer" },
    })

    media.setMuted(true)
    expect(audioTrack.enabled).toBe(false)
    media.close()
    expect(audioTrack.stop).toHaveBeenCalled()
  })
})

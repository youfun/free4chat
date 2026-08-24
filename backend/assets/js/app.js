import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"

const ICE_SERVERS = [{urls: "stun:stun.l.google.com:19302"}]
const AUDIO_CONSTRAINTS = {
  advanced: [
    {autoGainControl: true},
    {noiseSuppression: true},
    {echoCancellation: true}
  ]
}

const WebRTC = {
  async mounted() {
    this.pc = new RTCPeerConnection({iceServers: ICE_SERVERS})
    this.localTracksAdded = false
    this.streamToPeer = new Map()
    this.pendingStreams = new Map()
    this.visualizers = new Map()
    this.offerQueue = Promise.resolve()
    this.channel = null
    this.socket = null

    this.pc.onicecandidate = (event) => {
      if (!event.candidate || !this.channel) return
      this.channel.push("ice_candidate", {body: JSON.stringify(event.candidate)})
    }

    this.pc.onconnectionstatechange = () => {
      if (this.pc.connectionState === "failed") {
        console.error("WebRTC connection failed")
      }
    }

    this.pc.ontrack = (event) => {
      const stream = event.streams[0]
      if (!stream) return
      const peerId = this.streamToPeer.get(stream.id)
      if (!peerId) {
        console.warn("Unknown remote stream", stream.id)
        return
      }
      this.attachStream(peerId, stream)
    }

    this.handleEvent("channel_mute", ({muted}) => {
      this.localStream?.getAudioTracks().forEach((track) => {
        track.enabled = !muted
      })
      this.channel?.push("mute", {muted})
    })

    this.handleEvent("channel_text", ({text}) => {
      this.channel?.push("textEvent", {data: text})
    })

    this.observer = new MutationObserver(() => this.flushPendingStreams())
    this.observer.observe(document.body, {childList: true, subtree: true})

    const roomId = this.el.dataset.roomId
    const nickname = this.el.dataset.nickname
    if (!roomId || !nickname) return

    try {
      const tmp = await navigator.mediaDevices.getUserMedia({audio: true})
      tmp.getTracks().forEach((track) => track.stop())
      this.localStream = await navigator.mediaDevices.getUserMedia({
        audio: AUDIO_CONSTRAINTS
      })
      const localAudio = document.getElementById("local-audio")
      if (localAudio) localAudio.srcObject = this.localStream
      this.startVisualizer("local", this.localStream)
    } catch (error) {
      console.error("Unable to get local audio", error)
    }

    this.socket = new Socket("/socket", {params: {}})
    this.socket.connect()
    this.channel = this.socket.channel(`room:${roomId}`, {displayName: nickname})

    this.channel.on("sdp_offer", (payload) => {
      this.offerQueue = this.offerQueue
        .then(() => this.handleOffer(payload))
        .catch((error) => console.error("Failed to apply SDP offer", error))
    })

    this.channel.on("ice_candidate", (payload) => {
      if (!payload?.body) return
      this.pc.addIceCandidate(JSON.parse(payload.body)).catch((error) => {
        console.error("Failed to add ICE candidate", error)
      })
    })

    this.channel.on("peer_joined", (peer) => {
      this.pushEvent("peer_joined", peer)
    })

    this.channel.on("peer_left", (peer) => {
      this.pushEvent("peer_left", peer)
    })

    this.channel.on("peer_muted", (payload) => {
      this.pushEvent("peer_muted", payload)
    })

    this.channel.on("textEvent", (event) => {
      this.pushEvent("text_event", event.data || event)
    })

    this.channel
      .join()
      .receive("ok", (reply) => {
        this.pushEvent("signaling_joined", {
          peerId: reply.peerId,
          peers: reply.peers || []
        })
      })
      .receive("error", (reply) => {
        console.error("Unable to join signaling channel", reply)
        this.pushEvent("signaling_error", {reason: "failed to join room"})
      })
  },

  async handleOffer(payload) {
    ;(payload.streams || []).forEach((stream) => {
      this.streamToPeer.set(stream.streamId, stream.peerId)
    })

    await this.pc.setRemoteDescription({type: "offer", sdp: payload.body})

    if (!this.localTracksAdded && this.localStream) {
      this.localStream.getTracks().forEach((track) => {
        this.pc.addTrack(track, this.localStream)
      })
      this.localTracksAdded = true
    }

    const answer = await this.pc.createAnswer()
    await this.pc.setLocalDescription(answer)
    this.channel?.push("sdp_answer", {body: answer.sdp})
    this.flushPendingStreams()
  },

  attachStream(peerId, stream) {
    const audio = document.getElementById(`audio-${peerId}`)
    if (audio) {
      audio.srcObject = stream
      this.startVisualizer(peerId, stream)
    } else {
      this.pendingStreams.set(peerId, stream)
    }
  },

  flushPendingStreams() {
    for (const [peerId, stream] of this.pendingStreams.entries()) {
      const audio = document.getElementById(`audio-${peerId}`)
      if (audio) {
        audio.srcObject = stream
        this.startVisualizer(peerId, stream)
        this.pendingStreams.delete(peerId)
      }
    }
  },

  startVisualizer(id, stream) {
    if (!stream) return
    const canvas = document.getElementById(`viz-${id}`)
    if (!canvas) return
    this.stopVisualizer(id)

    const audioCtx = new AudioContext()
    const analyser = audioCtx.createAnalyser()
    const source = audioCtx.createMediaStreamSource(stream)
    source.connect(analyser)
    analyser.fftSize = 256
    const dataArray = new Uint8Array(analyser.frequencyBinCount)
    const canvasCtx = canvas.getContext("2d")
    let frame = 0

    const draw = () => {
      frame = requestAnimationFrame(draw)
      analyser.getByteFrequencyData(dataArray)
      const width = canvas.width
      const height = canvas.height
      canvasCtx.clearRect(0, 0, width, height)
      const barWidth = 4
      let x = 0
      for (let i = 0; i < dataArray.length && x < width; i++) {
        const barHeight = dataArray[i] / 2
        canvasCtx.fillStyle = "#ffffff"
        canvasCtx.fillRect(x, height / 2 - barHeight / 2, barWidth, barHeight)
        x += barWidth + 2
      }
    }

    if (audioCtx.state === "suspended") audioCtx.resume()
    draw()
    this.visualizers.set(id, {audioCtx, frame})
  },

  stopVisualizer(id) {
    const viz = this.visualizers.get(id)
    if (!viz) return
    cancelAnimationFrame(viz.frame)
    viz.audioCtx.close()
    this.visualizers.delete(id)
  },

  destroyed() {
    this.observer?.disconnect()
    for (const id of [...this.visualizers.keys()]) this.stopVisualizer(id)
    this.localStream?.getTracks().forEach((track) => track.stop())
    this.pc?.close()
    this.channel?.leave()
    this.socket?.disconnect()
  }
}

const CopyLink = {
  mounted() {
    this.el.addEventListener("click", async () => {
      const roomId = this.el.dataset.roomId
      const url = `${window.location.origin}/room/${encodeURIComponent(roomId)}`
      try {
        await navigator.clipboard.writeText(url)
      } catch (_error) {
        window.prompt("Copy room link", url)
      }
      const original = this.el.dataset.label || this.el.textContent
      this.el.dataset.label = original
      this.el.textContent = "Copied"
      this.el.classList.add("is-copied")
      clearTimeout(this.timer)
      this.timer = setTimeout(() => {
        this.el.textContent = this.el.dataset.label
        this.el.classList.remove("is-copied")
      }, 1500)
    })
  },
  destroyed() {
    clearTimeout(this.timer)
  }
}

const csrfToken = document
  .querySelector("meta[name='csrf-token']")
  .getAttribute("content")

const liveSocket = new LiveSocket("/live", Socket, {
  params: {_csrf_token: csrfToken},
  hooks: {WebRTC, CopyLink}
})

liveSocket.connect()
window.liveSocket = liveSocket

export const LOCAL_PEER_ID = "local-peer"

export const GET_API_SERVER_URL = () => {
  const serverUrl = process.env.NEXT_PUBLIC_API_SERVER_URL
  if (!serverUrl) {
    throw new Error("NEXT_PUBLIC_API_SERVER_URL is required")
  }
  return serverUrl
}

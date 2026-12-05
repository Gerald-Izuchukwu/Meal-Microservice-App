import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import App from './App.jsx'
import { loadAuthConfig } from './api.js'

// Pick the auth mode (Cognito or legacy) from /config.json before the first render. Never rejects.
loadAuthConfig().then(() => {
  createRoot(document.getElementById('root')).render(<StrictMode><App /></StrictMode>)
})

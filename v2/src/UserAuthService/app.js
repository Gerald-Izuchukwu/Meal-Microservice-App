const dotenv = require('dotenv')
dotenv.config({path: './config.env'})
const express = require('express')
const morgan = require('morgan')
const cors = require('cors')
const app = express()
const connectDB = require('./database/db')
const UserRouter = require('./routes/userRoutes')
connectDB()

app.use(express.static('public'));
app.set('view engine', 'ejs');
app.use(cors({
  origin: ['http://localhost:80'],
  credentials: true,
  methods: ['GET', 'POST', 'PUT', 'DELETE', 'OPTIONS'],
  allowedHeaders: ['Authorization', 'Content-Type'],
}))
app.use(morgan('dev'))

app.use(express.urlencoded({extended: false}))
app.use(express.json())

app.get('/meal-api/v2/auth/health', (req, res)=>{
    res.status(200).json({
        status: "success",
        message: "User-Auth Service is running"
    })
})

app.use('/meal-api/v2/auth/', UserRouter)
app.get('./', (req, res)=>{
    res.redirect()

})

const PORT = process.env.PORT || 9602
app.listen(PORT, ()=>{
    console.log(`User-Auth Service Server is running on ${PORT},`);
})
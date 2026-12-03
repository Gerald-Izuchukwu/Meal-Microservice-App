const dotenv = require('dotenv')
dotenv.config({path: './config.env'})
const express = require('express')
const morgan = require('morgan')
const cors = require('cors')
const app = express()
const connectDB = require('./database/db')
const { startOrderConsumer } = require('./order.sqs')
const { handleOrderMessage } = require('./controllers/OrderContrl')
const OrderRouter = require('./routes/orderRoutes')
connectDB()
startOrderConsumer(handleOrderMessage)

app.use(morgan('dev'))
app.use(cors())


app.use(express.urlencoded({extended: false}))
app.use(express.json())

app.get('/meal-api/v2/order/health', (req, res)=>{
    res.status(200).json({
        status: "success",
        message: "Order Service is running"
    })
})

//mounting routers
app.use('/meal-api/v2/order/', OrderRouter)


const PORT = process.env.PORT || 9600
app.listen(PORT, ()=>{
    console.log(`Order Service Server is running on ${PORT}`);
})
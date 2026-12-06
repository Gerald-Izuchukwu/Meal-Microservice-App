const fs = require('fs')
const Order = require('../models/OrderModel')
const { sendToProduct, sendToDelivery } = require('../order.sqs')

const calcDeliveryTime = (timestamp, hoursToAdd, minutesToAdd)=>{
    const newDate = new Date(timestamp)
    newDate.setHours(newDate.getHours() + hoursToAdd);
    newDate.setMinutes(newDate.getMinutes() + minutesToAdd);
    const dateAndTime = newDate.toISOString().split('.')[0]
    return dateAndTime.split('T').join(' ')
}


// queue-driven now: called by the ORDER consumer (started in app.js), no longer an HTTP handler
const isDuplicateKey = (err)=> err && err.code === 11000

// Idempotent: SQS is at-least-once, so the same ORDER message can arrive more than once.
// The idempotency key is stored on the order (unique index). On a duplicate no new order is created;
// the existing one is re-forwarded, so a crash between "order saved" and "messages sent" still completes.
// Re-forwarding is safe: delivery dedups on the same key, and product ignores replies nobody waits for.
const handleOrderMessage = async({dataToSend, user, correlationId}, messageId)=>{
    const key = correlationId || messageId
    const {food, timestamp} = dataToSend
    const estimatedDeliveryTime = calcDeliveryTime(timestamp, 1, 45)
    let totalPrice = 0
    for(let i=0; i<food.length; i++){
        totalPrice += food[i].price
    }
    const order = {
        food,
        address: "userAddress", // Correct this later to be the main user address
        user, 
        takeOut: true,
        paymentOnDelivery: false,
        totalPrice,
        estimatedDeliveryTime: estimatedDeliveryTime.toString(),
        delivered: false,
        isCanceled: false,
        isAssigned: false,
        assignedTo: 'none',
        correlationId: key
    }
    await Order.init() // make sure the unique index exists before the first insert
    let created
    try {
        created = await Order.create(order)
    } catch (err) {
        if (!isDuplicateKey(err)) throw err
        console.log(`ORDER message ${key} already processed, not creating a second order`)
        created = await Order.findOne({correlationId: key})
    }
    await sendToDelivery({order, correlationId: key})   // delivery service creates the Delivery record
    await sendToProduct({data: created, correlationId}) // reply to the waiting buyFood request
}


const getOrders = async(req, res)=>{
    try {
        const email = req.user.email
        const orders = await Order.find({user: email})
        if(!orders){
            console.log('No orders found');
            return res.status(400).send('We couldnt find any order')
        }
        return res.status(200).json({count: orders.length, orders})
        
    } catch (error) {
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message)
    }
}
// get a particular order
const getAnOrder = async (req, res)=>{
    try {
        const id = req.params.id
        const order = await Order.findById(id)
        if(!order){
            console.log('Couldnt find that order');
            return res.status(404).send("No order found")
        }
        if(order.user !== req.user.email){
            console.log('Order doesnt belong to the user');
            return res.status(404).send("No order found")            
        }
        return res.status(200).json({order})
    } catch (error) {
        if (error.name === 'CastError') return res.status(400).send(`Invalid ${error.path}`) // malformed id/value -> 400, not 500
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message)
    }
}


// update an order - this route is just to showcase development skill, normally orders should not be edited after they are 
// made, they can only be cancelled
const updateOrder = async(req, res)=>{
    try {
        const orderId = req.params.id
        const order = await Order.findById(orderId)
        if(!order){
            console.log('No such order');
            return res.status(404).send("No order found")
        }
        if(order.user !== req.user.email){
            console.log('Order doesnt belong to the user');
            return res.status(404).send("No order found")            
        }
        // Only these fields may be changed by the customer; everything else in the body is ignored.
        const body = req.body || {}
        const allowed = {}
        if (body.address !== undefined) allowed.address = body.address
        if (body.isCanceled !== undefined) allowed.isCanceled = body.isCanceled
        if (!Object.keys(allowed).length) {
            return res.status(400).send('Nothing to update: only address and isCanceled can be changed')
        }
        const updatedOrder = await Order.findByIdAndUpdate(orderId, {$set: allowed}, {new: true, runValidators: true})
        return res.status(201).json({
            msg: "Order Updated",
            Order: updatedOrder
        })
    } catch (error) {
        if (['CastError', 'ValidationError'].includes(error.name)) return res.status(400).send(error.name === 'CastError' ? `Invalid ${error.path}` : error.message) // bad input -> 400, not 500
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message)
    }
}

// delete an order/ cancel an order
const deleteOrder = async(req, res)=>{
    try {
        const id = req.params.id
        const order = await Order.findById(id)
        if(!order){
            console.log('Couldnt find that order');
            return res.status(404).send("No order found")
        }
        if(order.user !== req.user.email){
            console.log('Order doesnt belong to the user');
            return res.status(404).send("No order found")            
        }
        await Order.findByIdAndDelete(id)
        return res.status(200).send('Order has been deleted')
    } catch (error) {
        if (error.name === 'CastError') return res.status(400).send(`Invalid ${error.path}`) // malformed id/value -> 400, not 500
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message)      
    }
}

const deleteAllOrders = async(req, res)=>{
    try {
        await Order.deleteMany({user:req.user.email})
        return res.status(200).send('All Orders have been deleted')
    } catch (error) {
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message)
    }
}

// completed order route - a user should mark an order completed when they receive the order
const receivedOrder = async (req, res) => {
    try {
        const orderId = req.params.id;

        // Find the order by orderId
        const order = await Order.findById(orderId);

        // a non-owner gets the same 404 as a missing order, so order ids cannot be probed
        if (!order || order.user !== req.user.email) {
            return res.status(404).json({ message: 'Order not found' });
        }

        // Update the order's completed status
        order.delivered = true;
        await order.save();
        

        return res.status(200).json({ message: 'Order has been received therefore marked as completed' });

    } catch (error) {
        if (error.name === 'CastError') return res.status(404).json({ message: 'Order not found' }); // malformed id: same 404 as a missing order
        console.error(error);
        return res.status(500).json({ message: 'Internal Server Error ' + error  });
    }
}

const getPendingOrder = async(req, res)=>{
    try {
        const filter = {delivered : false, isCanceled : false}
        if (req.user.role !== 'admin') filter.user = req.user.email   // customers only see their own
        const pendingOrder = await Order.find(filter)
        if(!pendingOrder){
            console.log('No pending order at the moment')
            return res.status(400).send("No Pending Order at the moment")
        }
        return res.status(200).json({msg: "Here are the pending orders", pendingOrder})
    } catch (error) {
        console.log(error)
        return res.status(500).send('Internal Error ' + error.message)
    }


}

module.exports = {
    getOrders, 
    getAnOrder,  
    updateOrder, 
    deleteOrder, 
    deleteAllOrders, 
    handleOrderMessage, 
    receivedOrder,
    getPendingOrder
}
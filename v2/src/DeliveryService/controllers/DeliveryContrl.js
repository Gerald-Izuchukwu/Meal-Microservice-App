const Delivery = require('../models/Delivery')
const { consumeDeliveries } = require('../delivery.sqs')

const getPendingOrder = async(req, res)=>{
    try {
        // Agents get only what they need to deliver: no customer email, no food items.
        const pendingOrder = await Delivery.find({"Order.delivered" : false, "Order.isCanceled" : false})
            .select('Address EstimatedDeliveryTime PaymentOnDelivery Delivered DeliveredBy Order.totalPrice Order.isAssigned Order.assignedTo')
            .lean()
        if(!pendingOrder){
            console.log('No pending order at the moment')
            return res.status(400).send("No Pending Order at the moment")
        }
        return res.status(200).json({msg: "Here are the pending orders", count: pendingOrder.length, pendingOrder})
    } catch (error) {
        console.log(error)
        return res.status(500).send('Internal Error ' + error.message)
    }
}

const acceptToDeliverOrder = async(req, res)=>{
    try {
        const email = req.user.email
        const id = req.params.id
        const order = await Delivery.findById(id)
        if(!order){
            console.log('No order found or order might have been deleted')
            return res.status(404).send('No order found or order might have been deleted')
        }
        // already taken by another agent -> 409; the same agent accepting again stays 200 (idempotent)
        const assignedTo = order.Order && order.Order.isAssigned ? order.Order.assignedTo : null
        if (assignedTo && assignedTo !== 'none' && assignedTo !== email) {
            return res.status(409).send('Order already assigned')
        }
        const body = {

            "Order.isAssigned": true,
            "Order.assignedTo": email,
            "DeliveredBy": email,

        }
        const updatedOrder = await Delivery.findByIdAndUpdate(id, {$set: body}, {new: true} )
        console.log('Order assigned to be delivered')
        return res.status(200).send('Order has been assigned to you. Deliver ASAP!')
    } catch (error) {
        if (error.name === 'CastError') return res.status(400).send(`Invalid ${error.path}`) // malformed id/value -> 400, not 500
        console.log(error)
        return res.status(500).send('Internal Server Error ' + error.message)
    }

}

// Idempotent: SQS is at-least-once. The key (order correlationId, else SQS MessageId) is stored on the
// Delivery record with a unique index; a duplicate is logged and treated as done, so the consumer deletes it.
// Returns true when a record was created, false for a duplicate.
async function handleDeliveryMessage({ order, correlationId }, messageId) {
    console.log("Consuming from DELIVERY queue");
    const key = correlationId || messageId;
    const { paymentOnDelivery, estimatedDeliveryTime, assignedTo, delivered, address } = order;
    await Delivery.init(); // make sure the unique index exists before the first insert
    try {
        await Delivery.create({
            Order: order,
            PaymentOnDelivery: paymentOnDelivery,
            EstimatedDeliveryTime: estimatedDeliveryTime,
            DeliveredBy: assignedTo,
            Address: address,
            Delivered: delivered,
            correlationId: key,
        });
    } catch (err) {
        if (err && err.code === 11000) {
            console.log(`DELIVERY message ${key} already processed, not creating a second record`);
            return false;
        }
        throw err;
    }
    console.log("Delivery Saved to Database");
    return true;
}

function startDeliveryConsumer() {
    consumeDeliveries(handleDeliveryMessage);
}

const saveOrderToDatabase = async(req,res)=>{
    try {
        res.status(200).json({msg: "Delivery Service is Listening for Orders to be saved"})
        
    } catch (error) {
        console.log(error)
        return res.status(500).send('Internal Server Error ' + error.message)
    }
}

const deliveryComplete = async(req, res)=>{
    try {
        const email = req.user.email
        const id = req.params.id
        const order = await Delivery.findById(id)
        console.log(order);
        console.log(id);
        
        if(!order){
            console.log('No order found or order might have been deleted')
            return res.status(404).send('No order found or order might have been deleted')
        }
        if(order.DeliveredBy !== email){
            console.log('You cant complete this order since it wasnt assigned to you')
            return res.status(400).send('You cant complete this order since it wasnt assigned to you')
        }
        const body = {
            "Order.delivered": true,
            "Delivered": true
        }
        const completedOrder = await Delivery.findByIdAndUpdate(id, {$set: body}, {new: true, projection: 'Address EstimatedDeliveryTime PaymentOnDelivery Delivered DeliveredBy Order.totalPrice Order.isAssigned Order.assignedTo'}) // no customer email or food items, same as getPendingOrder
        return res.status(200).json({msg:'Order Successfully Delivered', completedOrder})
    } catch (error) {
        if (error.name === 'CastError') return res.status(400).send(`Invalid ${error.path}`) // malformed id/value -> 400, not 500
        console.log(error)
        return res.status(500).send('Internal Server Error ' + error.message)
    }
}    

module.exports = { getPendingOrder, saveOrderToDatabase, deliveryComplete, acceptToDeliverOrder, startDeliveryConsumer, handleDeliveryMessage }
// const Food = require('../models/FoodModel')
const {Soup, Swallow, SingleFood, Snacks, Drinks, Dish, Protien, Food, Cart} = require('../models/FoodModel')
const crypto = require('crypto')
const { sendOrder, startReplyConsumer } = require('../product.sqs')

// replies from the order service come back on the PRODUCT queue, matched by correlationId
const pending = new Map()
startReplyConsumer(({correlationId, data})=>{
    const p = pending.get(correlationId)
    if(p){ clearTimeout(p.t); pending.delete(correlationId); p.resolve(data) }
})
const waitForReply = (id, ms = 25000)=> new Promise((resolve)=>{
    const t = setTimeout(()=>{ pending.delete(id); resolve(null) }, ms)
    pending.set(id, {resolve, t})
})

const buyFood =async(req, res)=>{
    try {
        const {ids} = req.body || {};
        if(!Array.isArray(ids) || ids.length === 0) return res.status(400).send('No items to order') // was: 200 with an empty order
        const soup = await Soup.find({_id: {$in: ids}})
        const swallow = await Swallow.find({_id: {$in: ids}})
        const snacks = await Snacks.find({_id: {$in: ids}})
        const singleFood = await SingleFood.find({_id: {$in: ids}})
        const protien = await Protien.find({_id: {$in: ids}})
        const dish = await Dish.find({_id: {$in: ids}})
        const drinks = await Drinks.find({_id: {$in: ids}})
        const food = [
            ...soup, 
            ...swallow,
            ...snacks,
            ...singleFood,
            ...protien,
            ...dish,
            ...drinks,
        ]
        const dataToSend = {food, timestamp: Date.now()}
        const correlationId = crypto.randomUUID()
        const reply = waitForReply(correlationId)      // register BEFORE sending
        await sendOrder({dataToSend, user: req.user.email, correlationId})
        console.log("sent food to ORDER queue")
        const data = await reply
        if(!data) return res.status(202).json({msg: "Order received, still processing"})
        return res.status(200).json({data})            // same shape as before: {data: order}
    } catch (error) {
        if (error.name === 'CastError') return res.status(400).send(`Invalid ${error.path}`) // malformed id/value -> 400, not 500
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message)
    }

}

// type in the request -> model + canonical type stored on the item. "Drink" is an alias for "Drinks".
const ADD_FOOD_TYPES = {
    Dish: {model: Dish, type: "Dish"},
    Soup: {model: Soup, type: "Soup"},
    Swallow: {model: Swallow, type: "Swallow"},
    SingleFood: {model: SingleFood, type: "SingleFood"},
    Snacks: {model: Snacks, type: "Snacks"},
    Protien: {model: Protien, type: "Protien"},
    Drinks: {model: Drinks, type: "Drinks"},
    Drink: {model: Drinks, type: "Drinks"},
}
const isBlank = (v)=> v === undefined || v === null || (typeof v === 'string' && v.trim() === '')

const addFood = async(req, res)=>{
    try {
        const {name, description, type, discount, price} = req.body || {}

        // required: name, price, type for every type; description too for Dish
        const missing = ['name', 'price', 'type'].filter((f)=> isBlank((req.body || {})[f]))
        if (type === "Dish" && isBlank(description)) missing.push('description')
        if (missing.length) {
            return res.status(400).send(`Please enter all required fields: missing ${missing.join(', ')}`)
        }
        // price: a number >= 0 (a numeric string from a form input is accepted and stored as a number)
        const priceNum = typeof price === 'number' ? price : (typeof price === 'string' ? Number(price) : NaN)
        if (!Number.isFinite(priceNum) || priceNum < 0) {
            return res.status(400).send('price must be a number >= 0')
        }

        const entry = ADD_FOOD_TYPES[type]
        if (!entry) {
            return res.status(400).json({
                status: "Bad Request",
                mesage : "type field incorrectly filled"
            })
        }

        // Dish also stores description and discount; every item stores its canonical type
        const doc = entry.type === "Dish"
            ? {name, description, price: priceNum, discount, type: "Dish"}
            : {name, price: priceNum, type: entry.type}
        const created = await entry.model.create(doc)
        return res.status(201).json({
            status: "Success",
            message: "Food Created Successfully",
            food: created
        })
    } catch (error) {
        if (['CastError', 'ValidationError'].includes(error.name)) return res.status(400).send(error.name === 'CastError' ? `Invalid ${error.path}` : error.message) // bad input -> 400, not 500
        if (error.code === 11000) return res.status(409).send('A food with this name or description already exists') // duplicate Dish -> 409, not 500
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message)
    }

}

// One cart per user, keyed on the signed-in user's email. A second add updates the same cart.
const addToCart = async(req, res)=>{
    try {
        const {ids} = req.body || {}
        if(!Array.isArray(ids) || ids.length === 0){
            return res.status(400).send('No items to add to Cart')
        }
        await Cart.findOneAndUpdate(
            {name: req.user.email},
            {$addToSet: {cart: {$each: ids}}},
            {upsert: true, new: true, runValidators: true}
        )
        return res.status(200).send("item added to cart")
    } catch (error) {
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message)  
    }
}

const getFood = async(req, res)=>{
    try {
        const soups = await Soup.find()
        const swallow = await Swallow.find()
        const snacks = await Snacks.find()
        const singleFood = await SingleFood.find()
        const protien = await Protien.find()
        const dish = await Dish.find()
        const drinks = await Drinks.find()
        const food = [
            {
                "soups": {...soups}, 
                "swallow": {...swallow} ,
                "singleFood": {...singleFood},
                "snacks": {...snacks},
                "drinks": {...drinks},
                "dish": {...dish},
                "protiens": {...protien}
            }
        ]
        return res.status(200).json({food})
    } catch (error) {
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message)
    }
}

const getFoodBasedOnType = async (req, res) => {
    try {
        const { type } = req.query;
        if (typeof type !== 'string' || !type) {
            return res.status(400).send('Please provide a valid food type');
        }
        const formatedType = type.toLowerCase()

        let foods;

        switch (formatedType) {
            case 'soup':
                foods = await Soup.find();
                break;
            case 'snacks':
                foods = await Snacks.find();
                break;
            case 'swallow':
                foods = await Swallow.find();
                break;
            case 'singlefood':
                foods = await SingleFood.find();
                break;
            case 'protien':
                foods = await Protien.find();
                break;
            case 'dish':
                foods = await Dish.find();
                break;
            case 'drinks':
                foods = await Drinks.find();
                break;
            default:
                return res.status(400).send('Invalid food type');
        }

        if (!foods || foods.length === 0) {
            console.log(`No ${type} found`);
            return res.status(400).send(`We couldn't find any ${type}`);
        }

        return res.status(200).json({ [type] : foods });
    } catch (error) {
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message);
    }
}

// get a particular food
const getAFood = async (req, res) => {
    try {

        const { id } = req.params;
        const {type} = req.query
        if (typeof type !== 'string' || !type) {
            return res.status(400).send('Please provide a valid food type');
        }
        let foodModel;

        switch (type) {
            case 'Soup':
                foodModel = Soup;
                break;
            case 'Snacks':
                foodModel = Snacks;
                break;
            case 'Swallow':
                foodModel = Swallow;
                break;
            case 'SingleFood':
                foodModel = SingleFood;
                break;
            case 'Protien':
                foodModel = Protien;
                break;
            case 'Dish':
                foodModel = Dish;
                break;
            case 'Drinks':
                foodModel = Drinks;
                break;
            default:
                return res.status(400).send('Invalid food type');
        }

        const food = await foodModel.findById(id);

        if (!food) {
            console.log(`Couldn't find that ${type}`);
            return res.status(404).send(`No ${type} found`);
        }

        return res.status(200).json({ food });
    } catch (error) {
        if (error.name === 'CastError') return res.status(400).send(`Invalid ${error.path}`) // malformed id/value -> 400, not 500
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message);
    }
};

// update a food, also be used to discount food
const updateFood = async(req, res)=>{
    try {
        // const type = req.body.type
        const {id} = req.params
        const {type} = req.query
        if (typeof type !== 'string' || !type) {
            return res.status(400).send('Please provide a valid food type');
        }
        let food
        let foodModel;

        switch (type.toLowerCase()) {
            case 'soup':
                food = await Soup.findById(id);
                foodModel = Soup
                break;
            case 'snacks':
                food = await Snacks.findById(id);
                foodModel= Snacks
                break;
            case 'swallow':
                food = await Swallow.findById(id);
                foodModel = Swallow
                break;
            case 'singlefood':
                food = await SingleFood.findById(id);
                foodModel = SingleFood
                break;
            case 'protien':
                food = await Protien.findById(id);
                foodModel = Protien
                break;
            case 'dish':
                food = await Dish.findById(id);
                foodModel = Dish
                break;
            case 'drinks':
                food = await Drinks.findById(id);
                foodModel = Drinks
                break;
            default:
                return res.status(400).send('Invalid food type');
        }

        
        if(!food){
            console.log('No such Food');
            return res.status(400).send("Food doesnt exist")
        }
        const updatedFood = await foodModel.findByIdAndUpdate(id, {$set: req.body}, {new: true})
        return res.status(201).json({
            msg: "Food Updated",
            Food: updatedFood
        })
    } catch (error) {
        if (['CastError', 'ValidationError'].includes(error.name)) return res.status(400).send(error.name === 'CastError' ? `Invalid ${error.path}` : error.message) // bad input -> 400, not 500
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message)
    }
}
// delete this food
const deleteFood = async (req, res) => {
    try {
        const { id } = req.params;
        const {type} = req.query
        if (typeof type !== 'string' || !type) {
            return res.status(400).send('Please provide a valid food type');
        }
        let foodModel;

        switch (type) {
            case 'Soup':
                foodModel = Soup;
                break;
            case 'Snacks':
                foodModel = Snacks;
                break;
            case 'Swallow':
                foodModel = Swallow;
                break;
            case 'SingleFood':
                foodModel = SingleFood;
                break;
            case 'Protien':
                foodModel = Protien;
                break;
            case 'Dish':
                foodModel = Dish;
                break;
            case 'Drinks':
                foodModel = Drinks;
                break;
            default:
                return res.status(400).send('Invalid food type');
        }

        const food = await foodModel.findByIdAndDelete(id);

        if (!food) {
            console.log(`Couldn't find that ${type}`);
            return res.status(404).send(`No ${type} found`);
        }

        return res.status(200).json({ food });
    } catch (error) {
        if (error.name === 'CastError') return res.status(400).send(`Invalid ${error.path}`) // malformed id/value -> 400, not 500
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message);
    }
};


// discount foods
const getDiscountedFood = async (req, res) => { //work on this, discounted food should not have type
    try {
        const { type } = req.query;
        if (typeof type !== 'string' || !type) {
            return res.status(400).send('Please provide a valid food type');
        }
        const formatedType = type.toLowerCase()
        let foodModel;

        switch (formatedType) {
            case 'soup':
                foodModel = Soup;
                break;
            case 'snacks':
                foodModel = Snacks;
                break;
            case 'swallow':
                foodModel = Swallow;
                break;
            case 'singlefood':
                foodModel = SingleFood;
                break;
            case 'protien':
                foodModel = Protien;
                break;
            case 'dish':
                foodModel = Dish;
                break;
            case 'drinks':
                foodModel = Drinks;
                break;
            default:
                return res.status(400).send('Invalid food type');
        }

        const foods = await foodModel.find();
        const discountedFood = foods.filter(food => food.discount === true);

        if (discountedFood.length <= 0) {
            return res.status(200).send(`Sorry, no discounted ${type} at the moment`);
        }

        return res.status(200).json({ discountedFood });
    } catch (error) {
        console.log(error);
        return res.status(500).send('Internal Server Error ' + error.message);
    }
};

module.exports = {
    addFood, 
    getAFood, 
    buyFood,
    getFood,
    addToCart,
    getFoodBasedOnType, 
    deleteFood, 
    updateFood, 
    getDiscountedFood, 
}

// routes for v1.2
// mark order as ready for pickup
// receive order sent 
//update a food (eg, update price)
// discount a food
// get all Orders from a user
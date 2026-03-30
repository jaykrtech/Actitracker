const express = require('express');
const mongoose = require('mongoose');
const cors = require('cors');
const dotenv = require('dotenv');
const { CloudinaryStorage } = require('multer-storage-cloudinary');
const cloudinary = require('cloudinary').v2;
const multer = require('multer');
const Certificate = require('./models/Certificate');

dotenv.config();

const app = express();
const PORT = process.env.PORT || 5000;

// Middleware
app.use(cors());
app.use(express.json());
app.use(express.urlencoded({ extended: true }));

// MongoDB Connection
mongoose.connect(process.env.MONGODB_URI)
  .then(() => console.log('Connected to MongoDB'))
  .catch((err) => console.error('Error connecting to MongoDB:', err.message));

// Cloudinary Configuration
cloudinary.config({
  cloud_name: process.env.CLOUDINARY_CLOUD_NAME,
  api_key: process.env.CLOUDINARY_API_KEY,
  api_secret: process.env.CLOUDINARY_API_SECRET,
});

// Multer & Cloudinary Storage Configuration
// resource_type: 'raw' for PDFs, 'image' for JPG/PNG. Strip extension from public_id to avoid double-extension.
const pdfStorage = new CloudinaryStorage({
  cloudinary: cloudinary,
  params: async (req, file) => ({
    folder: 'actitracker_certificates',
    resource_type: 'raw',
    public_id: `${Date.now()}-${file.originalname.replace(/\.[^.]+$/, '').replace(/[^a-zA-Z0-9]/g, '_')}`,
  }),
});

const imageStorage = new CloudinaryStorage({
  cloudinary: cloudinary,
  params: async (req, file) => ({
    folder: 'actitracker_certificates',
    resource_type: 'image',
    public_id: `${Date.now()}-${file.originalname.replace(/\.[^.]+$/, '').replace(/[^a-zA-Z0-9]/g, '_')}`,
  }),
});

// Dynamically choose storage based on file type
const dynamicStorage = {
  _handleFile(req, file, cb) {
    const isPdf = file.mimetype === 'application/pdf';
    const store = isPdf ? pdfStorage : imageStorage;
    store._handleFile(req, file, cb);
  },
  _removeFile(req, file, cb) {
    const isPdf = file.mimetype === 'application/pdf';
    const store = isPdf ? pdfStorage : imageStorage;
    store._removeFile(req, file, cb);
  },
};

const upload = multer({
  storage: dynamicStorage,
  limits: { fileSize: 10 * 1024 * 1024 }, // 10MB limit
  fileFilter: (req, file, cb) => {
    const allowed = ['image/jpeg', 'image/png', 'application/pdf'];
    if (allowed.includes(file.mimetype)) {
      cb(null, true);
    } else {
      cb(new Error('Only JPG, PNG, and PDF files are allowed!'));
    }
  },
});

// Routes

app.get('/', (req, res) => {
  res.json({ message: 'Actitracker API is running.', status: 'ok' });
});

// @route   POST /api/upload
// @desc    Upload a certificate and save data
app.post('/api/upload', (req, res) => {
  upload.single('file')(req, res, async (err) => {
    if (err) {
      console.error('Multer/Cloudinary error:', err);
      return res.status(400).json({ error: err.message || 'File upload failed' });
    }

    try {
      const { title, points, dateOfEvent } = req.body;

      if (!req.file) {
        return res.status(400).json({ error: 'No file uploaded' });
      }

      if (!title || !points || !dateOfEvent) {
        return res.status(400).json({ error: 'Title, points, and date of event are required' });
      }

      const newCertificate = new Certificate({
        title,
        points: Number(points),
        dateOfEvent: new Date(dateOfEvent),
        fileUrl: req.file.path,
      });

      await newCertificate.save();

      res.status(201).json({
        message: 'Certificate uploaded successfully',
        certificate: newCertificate,
      });
    } catch (error) {
      console.error('Error saving certificate:', error.message);
      res.status(500).json({ error: 'Failed to save certificate: ' + error.message });
    }
  });
});

// @route   GET /api/certificates
// @desc    Get all certificates
app.get('/api/certificates', async (req, res) => {
  try {
    const certificates = await Certificate.find().sort({ createdAt: -1 });
    res.status(200).json(certificates);
  } catch (error) {
    console.error('Error fetching certificates:', error.message);
    res.status(500).json({ error: 'Failed to fetch certificates' });
  }
});

// @route   DELETE /api/certificates/:id
// @desc    Delete a certificate
app.delete('/api/certificates/:id', async (req, res) => {
  try {
    const certificate = await Certificate.findByIdAndDelete(req.params.id);
    
    if (!certificate) {
      return res.status(404).json({ error: 'Certificate not found' });
    }

    // Optional: Add Cloudinary file deletion here if needed
    // const publicId = getPublicIdFromUrl(certificate.fileUrl);
    // await cloudinary.uploader.destroy(publicId);

    res.status(200).json({ message: 'Certificate deleted successfully' });
  } catch (error) {
    console.error('Error deleting certificate:', error.message);
    res.status(500).json({ error: 'Failed to delete certificate' });
  }
});

app.listen(PORT, () => {
  console.log(`Server is running on port ${PORT}`);
});
